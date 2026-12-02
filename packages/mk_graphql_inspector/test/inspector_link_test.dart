import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:gql/language.dart';
import 'package:gql_exec/gql_exec.dart';
import 'package:gql_link/gql_link.dart';
import 'package:mk_graphql_inspector/mk_graphql_inspector.dart';

class _ThrowingStore extends InspectorStore {
  @override
  InspectedCall begin(InspectedCall Function(int id) build) =>
      throw StateError('begin boom');
}

class _ThrowingUpdateStore extends InspectorStore {
  @override
  void update(InspectedCall call) => throw StateError('update boom');

  @override
  void addEvent(InspectedCall call, InspectedEvent e) =>
      throw StateError('addEvent boom');
}

class _FakeFile {
  @override
  String toString() => 'MultipartFile(secret-bytes)';
}

Request _req(
  String doc, {
  Map<String, dynamic> variables = const {},
  Map<String, String>? headers,
  String? name,
}) => Request(
  operation: Operation(document: parseString(doc), operationName: name),
  variables: variables,
  context: headers == null
      ? const Context()
      : Context.fromList([HttpLinkHeaders(headers: headers)]),
);

Response _resp(
  Map<String, dynamic>? data, {
  List<GraphQLError>? errors,
  int? status,
}) => Response(
  data: data,
  errors: errors,
  response: const {},
  context: status == null
      ? const Context()
      : Context.fromList([HttpLinkResponseContext(statusCode: status)]),
);

void main() {
  late InspectorStore store;
  var enabled = true;
  late InspectorLink link;

  setUp(() {
    store = InspectorStore();
    enabled = true;
    link = InspectorLink(store: store, isEnabled: () => enabled);
  });

  Stream<Response> run(Request r, Stream<Response> Function(Request) next) =>
      link.request(r, next);

  test('records a successful query', () async {
    final r = _req(
      'query Q { me { id } }',
      headers: {'Authorization': 'Bearer abc', 'X-Trace': 't1'},
      name: 'Q',
    );
    final out = await run(
      r,
      (_) => Stream.value(
        _resp({
          'me': {'id': '1'},
        }, status: 200),
      ),
    ).toList();
    expect(out, hasLength(1));
    final c = store.calls.single;
    expect(c.status, InspectedStatus.ok);
    expect(c.operationName, 'Q');
    expect(c.operationType.name, 'query');
    expect(c.responseData, {
      'me': {'id': '1'},
    });
    expect(c.httpStatus, 200);
    expect(c.duration, isNotNull);
    expect(c.requestHeaders['X-Trace'], 't1');
    expect(c.requestHeaders['Authorization'], isNot(contains('abc')));
  });

  test('records GraphQL errors and still yields the response', () async {
    final resp = _resp(
      null,
      errors: const [
        GraphQLError(
          message: 'nope',
          locations: [ErrorLocation(line: 1, column: 2)],
          path: ['a', 0],
        ),
      ],
    );
    final out = await run(
      _req('query Q { a }'),
      (_) => Stream.value(resp),
    ).toList();
    expect(out.single, same(resp));
    final c = store.calls.single;
    expect(c.status, InspectedStatus.graphqlError);
    expect(c.errors.single['message'], 'nope');
    expect(c.errors.single['path'], ['a', 0]);
  });

  test('records a transport exception and rethrows the same instance', () {
    final ex = ServerException(
      originalException: StateError('x'),
      parsedResponse: null,
    );
    expect(
      run(_req('query Q { a }'), (_) => Stream.error(ex)).toList(),
      throwsA(same(ex)),
    );
    return Future<void>.delayed(Duration.zero).then((_) {
      final c = store.calls.single;
      expect(c.status, InspectedStatus.transportError);
      expect(c.transportError, isNotEmpty);
      expect(c.duration, isNotNull);
    });
  });

  test('records each subscription event and marks completion', () async {
    final ctrl = StreamController<Response>();
    final seen = <Response>[];
    final done = run(
      _req('subscription S { t }'),
      (_) => ctrl.stream,
    ).forEach(seen.add);
    ctrl.add(_resp({'t': 1}));
    await Future<void>.delayed(Duration.zero);
    expect(store.calls.single.status, InspectedStatus.pending);
    expect(store.calls.single.events, hasLength(1));
    ctrl.add(_resp({'t': 2}));
    await ctrl.close();
    await done;
    final c = store.calls.single;
    expect(seen, hasLength(2));
    expect(c.operationType.name, 'subscription');
    expect(c.events.map((e) => e.data), [
      {'t': 1},
      {'t': 2},
    ]);
    expect(c.status, InspectedStatus.ok);
    expect(c.duration, isNotNull);
  });

  test('disabled forwards the very same stream and store stays empty', () {
    enabled = false;
    final stream = Stream<Response>.value(_resp({'a': 1}));
    final out = run(_req('query Q { a }'), (_) => stream);
    expect(identical(out, stream), isTrue);
    expect(store.calls, isEmpty);
  });

  test('a throwing isEnabled means disabled', () async {
    final l = InspectorLink(
      store: store,
      isEnabled: () => throw StateError('flag'),
    );
    final stream = Stream<Response>.value(_resp({'a': 1}));
    final out = l.request(_req('query Q { a }'), (_) => stream);
    expect(identical(out, stream), isTrue);
    expect(await out.toList(), hasLength(1));
    expect(store.calls, isEmpty);
  });

  test(
    'flag flipped off mid-flight: caller gets all, nothing recorded',
    () async {
      final ctrl = StreamController<Response>();
      final seen = <Response>[];
      final done = run(
        _req('subscription S { t }'),
        (_) => ctrl.stream,
      ).forEach(seen.add);
      ctrl.add(_resp({'t': 1}));
      await Future<void>.delayed(Duration.zero);
      enabled = false;
      store.clear();
      ctrl.add(_resp({'t': 2}));
      await ctrl.close();
      await done;
      expect(seen, hasLength(2));
      expect(store.calls, isEmpty);
    },
  );

  test(
    'non-encodable variables are recorded and request is untouched',
    () async {
      final vars = <String, dynamic>{'file': _FakeFile(), 'n': 1};
      final r = _req(
        'mutation M(\$file: Upload) { up(file: \$file) }',
        variables: vars,
      );
      Request? forwarded;
      await run(r, (q) {
        forwarded = q;
        return Stream.value(_resp({'up': true}));
      }).toList();
      expect(identical(forwarded, r), isTrue);
      expect(identical(r.variables, vars), isTrue);
      expect(vars['file'], isA<_FakeFile>());
      expect(store.calls.single.variables['n'], 1);
      expect(store.calls.single.status, InspectedStatus.ok);
    },
  );

  test('a throwing store does not affect the response', () async {
    for (final s in [_ThrowingStore(), _ThrowingUpdateStore()]) {
      final l = InspectorLink(store: s, isEnabled: () => true);
      final sub = await l
          .request(
            _req('subscription S { t }'),
            (_) => Stream.fromIterable([
              _resp({'t': 1}),
              _resp({'t': 2}),
            ]),
          )
          .toList();
      expect(sub, hasLength(2));
      final err = StateError('down');
      expect(
        l.request(_req('query Q { a }'), (_) => Stream.error(err)).toList(),
        throwsA(same(err)),
      );
    }
  });

  test('cancelling mid-stream after events keeps accumulated status', () async {
    final ctrl = StreamController<Response>();
    final sub = run(
      _req('subscription S { t }'),
      (_) => ctrl.stream,
    ).listen((_) {});
    ctrl.add(_resp({'t': 1}));
    await Future<void>.delayed(Duration.zero);
    await sub.cancel();
    final c = store.calls.single;
    // Events were received: cancel keeps the accumulated ok status.
    expect(c.status, InspectedStatus.ok);
    expect(c.events, hasLength(1));
  });

  test('an empty query stream is recorded as cancelled', () async {
    await run(_req('query Q { a }'), (_) => const Stream.empty()).toList();
    expect(store.calls.single.status, InspectedStatus.cancelled);
  });

  void collect(Object? v, List<String> out) {
    if (v is String) {
      out.add(v);
    } else if (v is Map) {
      for (final e in v.entries) {
        collect(e.key, out);
        collect(e.value, out);
      }
    } else if (v is Iterable) {
      for (final e in v) {
        collect(e, out);
      }
    } else if (v != null) {
      out.add(v.toString());
    }
  }

  List<String> allStrings(InspectedCall c) {
    final out = <String>[];
    collect(c.operationName, out);
    collect(c.document, out);
    collect(c.variables, out);
    collect(c.requestHeaders, out);
    collect(c.responseData, out);
    collect(c.errors, out);
    collect(c.transportError, out);
    for (final e in c.events) {
      collect(e.data, out);
      collect(e.errors, out);
    }
    return out;
  }

  test('secrets never appear in any stored string', () async {
    final secrets = ['hunter2', 'hunter3', 'topsecret', 'abc123', 'evt-pw'];
    final r = _req(
      'mutation Login { login(password: "hunter2", user: "u") { id } }',
      variables: {'password': 'hunter3', 'user': 'u'},
      headers: {'Authorization': 'Bearer topsecret'},
    );
    // query-style response with secrets in data and errors
    await run(
      r,
      (_) => Stream.value(
        _resp(
          {
            'login': {'id': '1', 'token': 'abc123'},
          },
          errors: const [
            GraphQLError(
              message: 'Invalid Bearer abc123 given',
              extensions: {'token': 'abc123'},
            ),
          ],
        ),
      ),
    ).toList();
    // subscription event + transport error text
    await run(
      _req('subscription S { t }'),
      (_) => Stream.fromIterable([
        _resp({'password': 'evt-pw'}),
      ]),
    ).toList();
    final ex = StateError(
      'at wss://h/g?token=abc123 Authorization: Bearer abc123',
    );
    await run(
      _req('query Q { a }'),
      (_) => Stream.error(ex),
    ).toList().catchError((Object _) => <Response>[]);
    expect(store.calls, hasLength(3));
    for (final c in store.calls) {
      for (final str in allStrings(c)) {
        for (final sec in secrets) {
          expect(str, isNot(contains(sec)), reason: 'in $str');
        }
      }
    }
    expect(store.calls.first.transportError, contains('wss://h/g'));
  });

  test(
    'error, data, done are forwarded in order without uncaught errors',
    () async {
      final uncaught = <Object>[];
      final err = StateError('blip');
      final st = StackTrace.fromString('custom-trace');
      final ctrl = StreamController<Response>();
      final events = <Object>[];
      await runZonedGuarded(() async {
        final done = Completer<void>();
        run(_req('subscription S { t }'), (_) => ctrl.stream).listen(
          (r) => events.add(r.data!),
          onError: (Object e, StackTrace s) {
            events.add(e);
            expect(s.toString(), 'custom-trace');
          },
          onDone: done.complete,
        );
        ctrl.add(_resp({'t': 1}));
        ctrl.addError(err, st);
        await Future<void>.delayed(Duration.zero);
        expect(store.calls.single.status, InspectedStatus.transportError);
        ctrl.add(_resp({'t': 2}));
        await ctrl.close();
        await done.future;
      }, (e, _) => uncaught.add(e));
      expect(uncaught, isEmpty);
      expect(events, [
        {'t': 1},
        same(err),
        {'t': 2},
      ]);
      final c = store.calls.single;
      expect(c.events, hasLength(2));
      // Recovered stream: completion makes it ok.
      expect(c.status, InspectedStatus.ok);
      expect(c.transportError, isNull);
    },
  );

  test('transportError is sticky when the stream never recovers', () async {
    final ctrl = StreamController<Response>();
    final done = Completer<void>();
    run(
      _req('subscription S { t }'),
      (_) => ctrl.stream,
    ).listen((_) {}, onError: (Object _) {}, onDone: done.complete);
    ctrl.addError(StateError('x'));
    unawaited(ctrl.close());
    await done.future;
    expect(store.calls.single.status, InspectedStatus.transportError);
  });

  test('cancel after an error cancels the downstream subscription', () async {
    var cancelled = false;
    final ctrl = StreamController<Response>(onCancel: () => cancelled = true);
    final sub = run(
      _req('subscription S { t }'),
      (_) => ctrl.stream,
    ).listen((_) {}, onError: (Object _) {});
    ctrl.addError(StateError('x'));
    await Future<void>.delayed(Duration.zero);
    await sub.cancel();
    expect(cancelled, isTrue);
    expect(store.calls.single.status, InspectedStatus.transportError);
  });

  test('cancel forwards onCancel; pause and resume are forwarded', () async {
    var paused = 0, resumed = 0, cancelled = 0;
    final ctrl = StreamController<Response>(
      onPause: () => paused++,
      onResume: () => resumed++,
      onCancel: () => cancelled++,
    );
    final sub = run(
      _req('subscription S { t }'),
      (_) => ctrl.stream,
    ).listen((_) {});
    await Future<void>.delayed(Duration.zero);
    sub.pause();
    await Future<void>.delayed(Duration.zero);
    sub.resume();
    await Future<void>.delayed(Duration.zero);
    await sub.cancel();
    expect([paused, resumed, cancelled], [1, 1, 1]);
  });

  test('first works on the returned stream', () async {
    final r = await run(
      _req('query Q { a }'),
      (_) => Stream.value(_resp({'a': 1})),
    ).first;
    expect(r.data, {'a': 1});
    expect(store.calls.single.status, InspectedStatus.ok);
  });

  test('broadcast downstream gives a broadcast stream', () async {
    final ctrl = StreamController<Response>.broadcast();
    final out = run(_req('subscription S { t }'), (_) => ctrl.stream);
    expect(out.isBroadcast, isTrue);
    final a = <Object?>[], b = <Object?>[];
    out.listen((r) => a.add(r.data));
    out.listen((r) => b.add(r.data));
    await Future<void>.delayed(Duration.zero);
    ctrl.add(_resp({'t': 1}));
    await Future<void>.delayed(Duration.zero);
    expect(a, [
      {'t': 1},
    ]);
    expect(b, a);
    expect(store.calls, hasLength(1));
  });

  test('a synchronous throw from forward propagates synchronously', () {
    expect(
      () => run(_req('query Q { a }'), (_) => throw StateError('sync')),
      throwsStateError,
    );
    expect(store.calls, isEmpty);
  });

  test('a response whose recording throws is not marked cancelled', () async {
    final l = InspectorLink(
      store: _ThrowingUpdateStore(),
      isEnabled: () => true,
    );
    final s = _ThrowingUpdateStore();
    final l2 = InspectorLink(store: s, isEnabled: () => true);
    await l
        .request(_req('query Q { a }'), (_) => Stream.value(_resp({'a': 1})))
        .toList();
    await l2
        .request(_req('query Q { a }'), (_) => Stream.value(_resp({'a': 1})))
        .toList();
    // update throws, so the call keeps whatever the link set on it.
    final c = s.calls.single;
    expect(c.status, isNot(InspectedStatus.cancelled));
  });

  test('error message and transport text are scrubbed by the link', () async {
    await run(
      _req('query Q { a }'),
      (_) => Stream.value(
        _resp(
          null,
          errors: const [
            GraphQLError(message: 'bad Bearer eyJhbGciOi.eyJzdWIi.sig'),
          ],
        ),
      ),
    ).toList();
    expect(store.calls.single.errors.single['message'], isNot(contains('eyJ')));
  });
}
