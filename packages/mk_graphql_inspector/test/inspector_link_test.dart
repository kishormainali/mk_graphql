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

  test('cancelling mid-stream marks the call cancelled', () async {
    final ctrl = StreamController<Response>();
    final sub = run(
      _req('subscription S { t }'),
      (_) => ctrl.stream,
    ).listen((_) {});
    ctrl.add(_resp({'t': 1}));
    await Future<void>.delayed(Duration.zero);
    await sub.cancel();
    final c = store.calls.single;
    expect(c.status, InspectedStatus.cancelled);
    expect(c.events, hasLength(1));
  });

  test('an empty query stream is recorded as cancelled', () async {
    await run(_req('query Q { a }'), (_) => const Stream.empty()).toList();
    expect(store.calls.single.status, InspectedStatus.cancelled);
  });

  test('secrets never appear in the stored call', () async {
    final r = _req(
      'mutation Login { login(password: "hunter2", user: "u") { id } }',
      variables: {'password': 'hunter3', 'user': 'u'},
      headers: {'Authorization': 'Bearer topsecret'},
    );
    await run(
      r,
      (_) => Stream.value(
        _resp({
          'login': {'id': '1'},
        }),
      ),
    ).toList();
    final c = store.calls.single;
    final all = [
      c.document,
      c.variables.toString(),
      c.requestHeaders.toString(),
      c.responseData.toString(),
      c.errors.toString(),
      '${c.transportError}',
    ].join('\n');
    for (final s in ['hunter2', 'hunter3', 'topsecret']) {
      expect(all, isNot(contains(s)));
    }
  });
}
