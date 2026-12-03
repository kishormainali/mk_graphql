import 'dart:convert';

import 'package:dio/dio.dart' as dio;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gql/language.dart';
import 'package:gql_exec/gql_exec.dart' as gql;
import 'package:gql_link/gql_link.dart';
import 'package:mk_graphql/mk_graphql.dart';
import 'package:mk_graphql_inspector/mk_graphql_inspector.dart';

class _ThrowingFlag extends ChangeNotifier implements ValueListenable<bool> {
  @override
  bool get value => throw StateError('flag broke');

  void poke() => notifyListeners();
}

class _StubAdapter implements dio.HttpClientAdapter {
  @override
  void close({bool force = false}) {}

  @override
  Future<dio.ResponseBody> fetch(
    dio.RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => dio.ResponseBody.fromString(
    jsonEncode({
      'data': {'x': 1},
    }),
    200,
    headers: {
      'content-type': ['application/json'],
    },
  );
}

class _Data {
  const _Data(this.x);
  final int x;
}

class _Req extends GraphQLRequest<_Data, Map<String, dynamic>> {
  const _Req()
    : super(
        fetchPolicy: FetchPolicy.networkOnly,
        headers: const {'Authorization': 'Bearer secret-token'},
      );

  @override
  Map<String, dynamic> get variables => const {'password': 'hunter2', 'n': 1};

  @override
  String get document => 'query Test(\$n: Int) { x }';

  @override
  String get operationName => 'Test';

  @override
  Map<String, dynamic> toJsonVars(Map<String, dynamic> vars) => vars;

  @override
  _Data parseData(Map<String, dynamic> json) => _Data(json['x'] as int);

  @override
  _Req copyWithRequest({
    Map<String, dynamic>? variables,
    FetchPolicy? fetchPolicy,
    ErrorPolicy? errorPolicy,
    Map<String, String>? headers,
    dio.CancelToken? cancelToken,
    _Data? optimisticResponse,
  }) => const _Req();
}

class _Fwd extends Link {
  int calls = 0;

  @override
  Stream<gql.Response> request(gql.Request request, [NextLink? forward]) {
    calls++;
    return Stream.value(const gql.Response(data: {'x': 1}, response: {}));
  }
}

gql.Request _gqlRequest() => gql.Request(
  operation: gql.Operation(
    document: parseString('query Q { x }'),
    operationName: 'Q',
  ),
);

void main() {
  test('defaults to disabled without a flag', () {
    final inspector = MkGraphQLInspector();
    addTearDown(inspector.dispose);
    expect(inspector.isEnabled, isFalse);
    expect(inspector.enabledListenable.value, isFalse);
  });

  test('rejects non-positive maxEntries', () {
    expect(() => MkGraphQLInspector(maxEntries: 0), throwsArgumentError);
  });

  test('follows the flag true->false->true', () {
    final flag = ValueNotifier(true);
    addTearDown(flag.dispose);
    final inspector = MkGraphQLInspector(enabled: flag);
    addTearDown(inspector.dispose);
    expect(inspector.isEnabled, isTrue);
    flag.value = false;
    expect(inspector.isEnabled, isFalse);
    flag.value = true;
    expect(inspector.isEnabled, isTrue);
  });

  Future<void> record(MkGraphQLInspector inspector) async {
    await inspector.link
        .request(
          _gqlRequest(),
          (r) => Stream.value(const gql.Response(response: {})),
        )
        .drain<void>();
  }

  test('flag off clears the store when clearOnDisable', () async {
    final flag = ValueNotifier(true);
    addTearDown(flag.dispose);
    final inspector = MkGraphQLInspector(enabled: flag);
    addTearDown(inspector.dispose);
    await record(inspector);
    expect(inspector.store.calls, hasLength(1));
    flag.value = false;
    expect(inspector.store.calls, isEmpty);
  });

  test('flag off keeps the store when clearOnDisable is false', () async {
    final flag = ValueNotifier(true);
    addTearDown(flag.dispose);
    final inspector = MkGraphQLInspector(enabled: flag, clearOnDisable: false);
    addTearDown(inspector.dispose);
    await record(inspector);
    flag.value = false;
    expect(inspector.store.calls, hasLength(1));
    await record(inspector);
    expect(inspector.store.calls, hasLength(1));
    flag.value = true;
    await record(inspector);
    expect(inspector.store.calls, hasLength(2));
  });

  test('dispose stops reacting and link forwards untouched', () async {
    final flag = ValueNotifier(true);
    addTearDown(flag.dispose);
    final inspector = MkGraphQLInspector(enabled: flag);
    await record(inspector);
    final store = inspector.store;
    inspector.dispose();
    expect(inspector.isEnabled, isFalse);
    expect(() => flag.value = false, returnsNormally);
    expect(() => flag.value = true, returnsNormally);

    final fwd = _Fwd();
    final events = await inspector.link
        .request(_gqlRequest(), fwd.request)
        .toList();
    expect(fwd.calls, 1);
    expect(events.single.data, {'x': 1});
    expect(store.calls, isEmpty);
    inspector.dispose(); // idempotent
  });

  test('a throwing flag never breaks anything', () async {
    final flag = _ThrowingFlag();
    addTearDown(flag.dispose);
    final inspector = MkGraphQLInspector(enabled: flag);
    addTearDown(inspector.dispose);
    expect(inspector.isEnabled, isFalse);
    expect(flag.poke, returnsNormally);
    final fwd = _Fwd();
    final events = await inspector.link
        .request(_gqlRequest(), fwd.request)
        .toList();
    expect(events, hasLength(1));
    expect(inspector.store.calls, isEmpty);
  });

  test('enabledListenable notifies UI listeners', () {
    final flag = ValueNotifier(false);
    addTearDown(flag.dispose);
    final inspector = MkGraphQLInspector(enabled: flag);
    addTearDown(inspector.dispose);
    final seen = <bool>[];
    inspector.enabledListenable.addListener(
      () => seen.add(inspector.enabledListenable.value),
    );
    flag.value = true;
    flag.value = false;
    expect(seen, [true, false]);
  });

  test('enabledListenable is constant false without a flag', () {
    final inspector = MkGraphQLInspector();
    final listenable = inspector.enabledListenable;
    expect(listenable.value, isFalse);
    expect(() => listenable.addListener(() {}), returnsNormally);
    expect(() => listenable.removeListener(() {}), returnsNormally);
    inspector.dispose();
  });

  test('end to end: recorded only while the flag is on', () async {
    final flag = ValueNotifier(true);
    addTearDown(flag.dispose);
    final inspector = MkGraphQLInspector(enabled: flag);
    addTearDown(inspector.dispose);
    final dioInstance = dio.Dio()..httpClientAdapter = _StubAdapter();
    addTearDown(() => dioInstance.close(force: true));
    final client = GraphQLClient(
      url: 'https://example.test/graphql',
      dio: dioInstance,
      interceptors: [_SecretHeaderLink(), inspector.link],
    );
    addTearDown(client.dispose);

    var responses = await client.request(const _Req()).toList();
    expect(responses.last.data?.x, 1);
    expect(inspector.store.calls, hasLength(1));
    final call = inspector.store.calls.single;
    expect(call.status, InspectedStatus.ok);

    expect(call.requestHeaders, isNotEmpty);
    final auth = call.requestHeaders.entries.where(
      (e) => e.key.toLowerCase() == 'authorization',
    );
    expect(auth, hasLength(1));
    expect(auth.single.value, '***');
    expect(call.variables['n'], 1);
    expect(call.variables['password'], '***');
    expect(call.responseData, isNotNull);
    expect(call.responseData.toString(), contains('x'));

    final strings = <String>[];
    void walk(Object? v) {
      if (v is Map) {
        v.forEach((k, val) {
          walk(k);
          walk(val);
        });
      } else if (v is Iterable) {
        v.forEach(walk);
      } else if (v != null) {
        strings.add(v.toString());
      }
    }

    walk(call.requestHeaders);
    walk(call.variables);
    walk(call.responseData);
    walk(call.document);
    walk(call.transportError);
    for (final e in call.events) {
      walk(e.data);
      walk(e.errors);
    }
    final all = strings.join('\n');
    expect(all, isNot(contains('secret-token')));
    expect(all, isNot(contains('hunter2')));

    flag.value = false;
    expect(inspector.store.calls, isEmpty);
    responses = await client.request(const _Req()).toList();
    expect(responses.last.data?.x, 1);
    expect(inspector.store.calls, isEmpty);
  });
}

class _SecretHeaderLink extends Link {
  @override
  Stream<gql.Response> request(gql.Request request, [NextLink? forward]) =>
      forward!(
        request.withContextEntry(
          const gql.HttpLinkHeaders(
            headers: {'Authorization': 'Bearer secret-token'},
          ),
        ),
      );
}
