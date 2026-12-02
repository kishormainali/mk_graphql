import 'dart:async';

import 'package:gql/ast.dart';
import 'package:gql/language.dart';
import 'package:gql_exec/gql_exec.dart';
import 'package:gql_link/gql_link.dart';

import '../model/inspected_call.dart';
import '../redaction/inspector_redaction.dart';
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
class InspectorLink extends Link {
  /// Creates a link recording into [store] while [isEnabled] returns true.
  InspectorLink({
    required this.store,
    required this.isEnabled,
    this.redaction = const InspectorRedaction(),
  });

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
    if (!enabled) return forward!(request);
    return _record(request, forward!);
  }

  // A manual controller rather than `async*`: an async* generator only
  // processes a consumer's cancel at its next yield, which would leave the
  // downstream (e.g. a subscription) running until the next event.
  Stream<Response> _record(Request request, NextLink forward) {
    late final StreamController<Response> controller;
    StreamSubscription<Response>? sub;
    InspectedCall? call;
    var isSubscription = false;
    var anyErrors = false;
    var finished = false;

    void fail(Object e, StackTrace st) {
      finished = true;
      final c = call;
      if (c != null) _safe(() => _onFailure(c, e));
      controller.addError(e, st);
      controller.close();
    }

    controller = StreamController<Response>(
      onListen: () {
        call = _safe(() => _begin(request));
        isSubscription = call?.operationType == OperationType.subscription;
        try {
          sub = forward(request).listen(
            (response) {
              final c = call;
              if (c != null) {
                final hadErrors = _safe(
                  () => _onResponse(c, response, isSubscription),
                );
                if (hadErrors ?? false) anyErrors = true;
              }
              controller.add(response);
            },
            onError: fail,
            onDone: () {
              finished = true;
              final c = call;
              if (c != null) {
                _safe(() => _onComplete(c, isSubscription, anyErrors));
              }
              controller.close();
            },
          );
        } catch (e, st) {
          fail(e, st);
        }
      },
      onPause: () => sub?.pause(),
      onResume: () => sub?.resume(),
      onCancel: () {
        if (!finished) {
          finished = true;
          final c = call;
          if (c != null) _safe(() => _onCancel(c));
        }
        return sub?.cancel();
      },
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
    return store.begin(
      (id) => InspectedCall(
        id: id,
        operationName: name ?? definition?.name?.value ?? 'Unknown',
        operationType: type,
        document: printed,
        variables: variables,
        requestHeaders: headers,
        startedAt: startedAt,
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
                'message': e.message,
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

  /// Records [response]; returns whether it carried GraphQL errors.
  bool _onResponse(InspectedCall call, Response response, bool subscription) {
    final data = redaction.json(response.data);
    final errors = _errorsOf(response);
    final now = DateTime.now();
    if (subscription) {
      store.addEvent(call, InspectedEvent(at: now, data: data, errors: errors));
    } else {
      call
        ..responseData = data
        ..errors = errors
        ..status = errors.isNotEmpty
            ? InspectedStatus.graphqlError
            : InspectedStatus.ok;
    }
    final http = response.context.entry<HttpLinkResponseContext>();
    if (http != null) call.httpStatus = http.statusCode;
    call.duration = now.difference(call.startedAt);
    store.update(call);
    return errors.isNotEmpty;
  }

  void _onComplete(InspectedCall call, bool subscription, bool anyErrors) {
    call.duration = DateTime.now().difference(call.startedAt);
    if (subscription) {
      if (call.status == InspectedStatus.pending) {
        call.status = anyErrors
            ? InspectedStatus.graphqlError
            : InspectedStatus.ok;
      }
    } else if (call.status == InspectedStatus.pending) {
      call.status = InspectedStatus.cancelled;
    }
    store.update(call);
  }

  void _onFailure(InspectedCall call, Object error) {
    var text = error.toString();
    try {
      text = redaction.document(text);
    } catch (_) {}
    if (text.length > _maxErrorLength) {
      text = text.substring(0, _maxErrorLength);
    }
    call
      ..status = InspectedStatus.transportError
      ..transportError = text
      ..duration = DateTime.now().difference(call.startedAt);
    store.update(call);
  }

  void _onCancel(InspectedCall call) {
    call.duration = DateTime.now().difference(call.startedAt);
    if (call.status == InspectedStatus.pending) {
      call.status = InspectedStatus.cancelled;
    }
    store.update(call);
  }
}
