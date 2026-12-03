import 'dart:async';

import 'package:gql/ast.dart';
import 'package:gql/language.dart';
import 'package:gql_exec/gql_exec.dart';
import 'package:gql_link/gql_link.dart';

import '../model/inspected_call.dart';
import '../redaction/inspector_redaction.dart';
import '../screen/screen_tracker.dart';
import '../store/inspector_store.dart';

/// A [Link] that records GraphQL traffic into an [InspectorStore].
///
/// Place it after `TypenameLink` and before the logger so that it sees the
/// final document and headers. Recording never affects traffic: responses,
/// errors and their order are forwarded exactly as produced downstream, and
/// any failure while recording is swallowed.
///
/// [isEnabled] is evaluated once per request. When it returns false (or
/// throws) the downstream stream is returned untouched.
///
/// Transparency notes: `forward` is called eagerly at request time (a
/// synchronous throw propagates exactly as without the link) but the call is
/// recorded, and `startedAt` set, when the returned stream is first
/// listened to. Events take one extra microtask to pass through. A
/// single-subscription downstream stays single-subscription; a broadcast
/// one yields a broadcast stream.
///
/// Status rules: a query's latest response wins (ok / graphqlError). A
/// transport error sets `transportError`; if the stream then recovers with
/// a response, the status follows that response (for subscriptions back to
/// pending, so completion makes it ok / graphqlError), otherwise
/// `transportError` sticks. When the stream completes or is cancelled and
/// the status is still pending, it becomes ok / graphqlError if any
/// response was received (even one that failed to record), else
/// `cancelled`.
class InspectorLink extends Link {
  /// Creates a link recording into [store] while [isEnabled] returns true.
  InspectorLink({
    required this.store,
    required this.isEnabled,
    this.redaction = const InspectorRedaction(),
    this.currentScreen,
  });

  /// Reports the screen showing right now; each call records it when it
  /// starts. `null` leaves calls without a screen.
  final InspectorScreenVisit? Function()? currentScreen;

  /// Where calls are recorded.
  final InspectorStore store;

  /// Read once per request; false (or a throw) disables recording.
  final bool Function() isEnabled;

  /// Redaction applied to everything captured.
  final InspectorRedaction redaction;

  static const int _maxErrorLength = 1000;

  @override
  Stream<Response> request(Request request, [NextLink? forward]) {
    assert(forward != null, 'InspectorLink must be followed by another link.');
    var enabled = false;
    try {
      enabled = isEnabled();
    } catch (_) {
      enabled = false;
    }
    final downstream = forward!(request);
    if (!enabled) return downstream;
    return _record(request, downstream);
  }

  Stream<Response> _record(Request request, Stream<Response> downstream) {
    late final StreamController<Response> controller;
    StreamSubscription<Response>? sub;
    InspectedCall? call;
    var isSubscription = false;
    var received = false;
    var anyErrors = false;
    var finished = false;
    var started = false;

    void add(Response r) {
      if (controller.isClosed) return;
      try {
        controller.add(r);
      } catch (_) {}
    }

    void addError(Object e, StackTrace st) {
      if (controller.isClosed) return;
      try {
        controller.addError(e, st);
      } catch (_) {}
    }

    void close() {
      if (controller.isClosed) return;
      try {
        controller.close();
      } catch (_) {}
    }

    void onListen() {
      if (started) return;
      started = true;
      call = _safe(() => _begin(request));
      isSubscription = call?.operationType == OperationType.subscription;
      try {
        sub = downstream.listen(
          (response) {
            received = true;
            if (response.errors?.isNotEmpty ?? false) anyErrors = true;
            final c = call;
            if (c != null) {
              _safe(() => _onResponse(c, response, isSubscription));
            }
            add(response);
          },
          // The raw stream keeps going after an error, so do not close or
          // mark the call finished here.
          onError: (Object e, StackTrace st) {
            final c = call;
            if (c != null) _safe(() => _onFailure(c, e));
            addError(e, st);
          },
          onDone: () {
            finished = true;
            final c = call;
            if (c != null) {
              _safe(() => _finalize(c, received, anyErrors));
            }
            close();
          },
        );
      } catch (e, st) {
        final c = call;
        if (c != null) _safe(() => _onFailure(c, e));
        finished = true;
        addError(e, st);
        close();
      }
    }

    FutureOr<void> onCancel() {
      if (!finished) {
        finished = true;
        final c = call;
        if (c != null) _safe(() => _finalize(c, received, anyErrors));
      }
      return sub?.cancel();
    }

    controller = downstream.isBroadcast
        ? StreamController<Response>.broadcast(
            onListen: onListen,
            onCancel: onCancel,
          )
        : StreamController<Response>(
            onListen: onListen,
            onPause: () => sub?.pause(),
            onResume: () => sub?.resume(),
            onCancel: onCancel,
          );
    return controller.stream;
  }

  T? _safe<T>(T Function() fn) {
    try {
      return fn();
    } catch (_) {
      return null;
    }
  }

  InspectedCall _begin(Request request) {
    final document = request.operation.document;
    final name = request.operation.operationName;
    final definition = _definitionFor(document, name);
    final type = definition?.type ?? OperationType.query;
    final printed = redaction.document(printNode(document));
    final vars = redaction.json(request.variables);
    final variables = vars is Map
        ? Map<String, Object?>.from(vars)
        : <String, Object?>{};
    final headers = redaction.headers(
      request.context.entry<HttpLinkHeaders>()?.headers ??
          const <String, String>{},
    );
    final startedAt = DateTime.now();
    InspectorScreenVisit? screen;
    try {
      screen = currentScreen?.call();
    } catch (_) {}
    return store.begin(
      (id) => InspectedCall(
        id: id,
        operationName: name ?? definition?.name?.value ?? 'Unknown',
        operationType: type,
        document: printed,
        variables: variables,
        requestHeaders: headers,
        startedAt: startedAt,
        // Route names can carry ids or tokens (`/reset?token=...`).
        screen: screen == null
            ? null
            : redaction.text(screen.name, maxLength: 200),
        visitId: screen?.id,
      ),
    );
  }

  OperationDefinitionNode? _definitionFor(DocumentNode doc, String? name) {
    OperationDefinitionNode? first;
    for (final d in doc.definitions) {
      if (d is! OperationDefinitionNode) continue;
      first ??= d;
      if (name != null && d.name?.value == name) return d;
    }
    return first;
  }

  List<Map<String, dynamic>> _errorsOf(Response response) {
    final errors = response.errors;
    if (errors == null || errors.isEmpty) return <Map<String, dynamic>>[];
    return [
      for (final e in errors)
        Map<String, dynamic>.from(
          redaction.json(<String, Object?>{
                'message': _scrub(e.message),
                if (e.locations != null)
                  'locations': [
                    for (final l in e.locations!)
                      <String, Object?>{'line': l.line, 'column': l.column},
                  ],
                if (e.path != null) 'path': e.path,
                if (e.extensions != null) 'extensions': e.extensions,
              })!
              as Map,
        ),
    ];
  }

  String _scrub(String text) {
    try {
      return redaction.text(text, maxLength: _maxErrorLength);
    } catch (_) {
      return InspectorRedaction.textUnavailable;
    }
  }

  void _onResponse(InspectedCall call, Response response, bool subscription) {
    final data = redaction.json(response.data);
    final errors = _errorsOf(response);
    final now = DateTime.now();
    final http = response.context.entry<HttpLinkResponseContext>();
    if (http != null) call.httpStatus = http.statusCode;
    call.duration = now.difference(call.startedAt);
    if (subscription) {
      // Recovered after a transport error: pending until completion.
      if (call.status == InspectedStatus.transportError) {
        call
          ..status = InspectedStatus.pending
          ..transportError = null;
      }
      // addEvent notifies, so no separate update (one notification/event).
      store.addEvent(call, InspectedEvent(at: now, data: data, errors: errors));
    } else {
      call
        ..responseData = data
        ..errors = errors
        ..transportError = null
        ..status = errors.isNotEmpty
            ? InspectedStatus.graphqlError
            : InspectedStatus.ok;
      store.update(call);
    }
  }

  void _finalize(InspectedCall call, bool received, bool anyErrors) {
    call.duration = DateTime.now().difference(call.startedAt);
    if (call.status == InspectedStatus.pending) {
      call.status = !received
          ? InspectedStatus.cancelled
          : anyErrors
          ? InspectedStatus.graphqlError
          : InspectedStatus.ok;
    }
    store.update(call);
  }

  void _onFailure(InspectedCall call, Object error) {
    String text;
    try {
      text = _scrub(error.toString());
    } catch (_) {
      text = InspectorRedaction.textUnavailable;
    }
    call
      ..status = InspectedStatus.transportError
      ..transportError = text
      ..duration = DateTime.now().difference(call.startedAt);
    store.update(call);
  }
}
