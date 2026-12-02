import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart' as dio;
import 'package:flutter_test/flutter_test.dart';
import 'package:gql/language.dart';
import 'package:gql_exec/gql_exec.dart' as gql;
import 'package:gql_link/gql_link.dart';
import 'package:mk_graphql/mk_graphql.dart';

class _StubAdapter implements dio.HttpClientAdapter {
  int calls = 0;

  @override
  void close({bool force = false}) {}

  @override
  Future<dio.ResponseBody> fetch(
    dio.RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls++;
    return dio.ResponseBody.fromString(
      jsonEncode({'data': <String, dynamic>{}}),
      200,
      headers: {
        'content-type': ['application/json'],
      },
    );
  }
}

class _FnLink extends Link {
  _FnLink(this._fn);

  final Stream<gql.Response> Function(gql.Request request, NextLink? forward)
  _fn;

  @override
  Stream<gql.Response> request(gql.Request request, [NextLink? forward]) =>
      _fn(request, forward);
}

class _Vars {
  const _Vars();
}

class _Data {
  const _Data();
}

class _Req extends GraphQLRequest<_Data, _Vars> {
  _Req();

  @override
  _Vars get variables => const _Vars();

  @override
  String get document => 'query Test { user { id } }';

  @override
  String get operationName => 'Test';

  @override
  Map<String, dynamic> toJsonVars(_Vars vars) => {};

  @override
  _Data parseData(Map<String, dynamic> json) => const _Data();

  @override
  _Req copyWithRequest({
    _Vars? variables,
    FetchPolicy? fetchPolicy,
    ErrorPolicy? errorPolicy,
    Map<String, String>? headers,
    dio.CancelToken? cancelToken,
    _Data? optimisticResponse,
  }) => _Req();
}

void main() {
  late _StubAdapter adapter;
  late dio.Dio dioInstance;

  setUp(() {
    adapter = _StubAdapter();
    dioInstance = dio.Dio()..httpClientAdapter = adapter;
  });

  GraphQLClient clientWith(List<Link> interceptors) => GraphQLClient(
    url: 'http://localhost/graphql',
    dio: dioInstance,
    interceptors: interceptors,
  );

  test('interceptors run after TypenameLink', () async {
    String? printed;
    final client = clientWith([
      _FnLink((request, forward) {
        printed = printNode(request.operation.document);
        return forward!(request);
      }),
    ]);

    await client.request(_Req()).drain<void>();

    expect(printed, contains('__typename'));
  });

  test('interceptors run in list order', () async {
    final order = <String>[];
    Link tag(String name) => _FnLink((request, forward) {
      order.add(name);
      return forward!(request);
    });
    final client = clientWith([tag('a'), tag('b')]);

    await client.request(_Req()).drain<void>();

    expect(order, ['a', 'b']);
  });

  test('interceptors run before the transport', () async {
    final client = clientWith([
      _FnLink(
        (request, forward) => Stream.value(
          const gql.Response(
            data: {
              'user': {'id': '1'},
            },
            response: {},
          ),
        ),
      ),
    ]);

    await client.request(_Req()).drain<void>();

    expect(adapter.calls, 0);
  });
}
