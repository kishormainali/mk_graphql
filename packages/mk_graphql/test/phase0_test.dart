import 'dart:async';

import 'package:dio/dio.dart' as dio;
import 'package:flutter_test/flutter_test.dart';
import 'package:gql_exec/gql_exec.dart' as gql;
import 'package:gql_link/gql_link.dart';
import 'package:mk_graphql/mk_graphql.dart';

class _Data {
  final String? id;
  final String? name;
  const _Data({this.id, this.name});
  factory _Data.fromJson(Map<String, dynamic> json) =>
      _Data(id: json['id'] as String?, name: json['name'] as String?);
  Map<String, dynamic> toJson() => {'id': id, 'name': name};
}

class _Vars {
  final String id;
  const _Vars(this.id);
  Map<String, dynamic> toJson() => {'id': id};
}

class _Mutation extends GraphQLRequest<_Data, _Vars> {
  @override
  final _Vars variables;
  const _Mutation(this.variables, {super.optimisticResponse, super.requestId});

  @override
  String get document => 'mutation Rename { rename { id name } }';

  @override
  String get operationName => 'Rename';

  @override
  Map<String, dynamic> toJsonVars(_Vars vars) => vars.toJson();

  @override
  _Data parseData(Map<String, dynamic> json) => _Data.fromJson(json);

  @override
  _Mutation copyWithRequest({
    _Vars? variables,
    FetchPolicy? fetchPolicy,
    ErrorPolicy? errorPolicy,
    Map<String, String>? headers,
    dio.CancelToken? cancelToken,
    _Data? optimisticResponse,
  }) => _Mutation(
    variables ?? this.variables,
    optimisticResponse: optimisticResponse ?? this.optimisticResponse,
    requestId: requestId,
  );
}

class _Query extends GraphQLRequest<_Data, _Vars> {
  @override
  final _Vars variables;
  const _Query(this.variables);

  @override
  String get document => 'query Test { user { id name } }';

  @override
  String get operationName => 'Test';

  @override
  Map<String, dynamic> toJsonVars(_Vars vars) => vars.toJson();

  @override
  _Data parseData(Map<String, dynamic> json) => _Data.fromJson(json);

  @override
  _Query copyWithRequest({
    _Vars? variables,
    FetchPolicy? fetchPolicy,
    ErrorPolicy? errorPolicy,
    Map<String, String>? headers,
    dio.CancelToken? cancelToken,
    _Data? optimisticResponse,
  }) => _Query(variables ?? this.variables);
}

/// Answers after a short delay, so an optimistic emission is observably
/// earlier than the real response.
class _SlowServerLink extends Link {
  @override
  Stream<gql.Response> request(gql.Request req, [NextLink? forward]) async* {
    await Future<void>.delayed(const Duration(milliseconds: 30));
    yield const gql.Response(data: {'id': '1', 'name': 'Server'}, response: {});
  }
}

void main() {
  group('optimistic responses', () {
    test('future() resolves to the server data, not the optimistic data', () {
      final client = GraphQLClient.fromLink(_SlowServerLink());
      final req = _Mutation(
        const _Vars('1'),
        optimisticResponse: const _Data(id: '1', name: 'Optimistic'),
      );

      expect(client.future(req).then((d) => d.name), completion('Server'));
    });

    test(
      'the optimistic layer is removed once the request completes',
      () async {
        final client = GraphQLClient.fromLink(_SlowServerLink());
        final req = _Mutation(
          const _Vars('1'),
          optimisticResponse: const _Data(id: '1', name: 'Optimistic'),
          requestId: 'm1',
        );

        await client.future(req);

        expect(
          client.cache.readQuery(req),
          isNull,
          reason:
              'a completed mutation must not leave its optimistic data behind',
        );
      },
    );

    test('the optimistic layer is removed when the consumer cancels', () async {
      final client = GraphQLClient.fromLink(_SlowServerLink());
      final req = _Mutation(
        const _Vars('1'),
        optimisticResponse: const _Data(id: '1', name: 'Optimistic'),
        requestId: 'm2',
      );

      final sub = client.request(req).listen((_) {});
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await sub.cancel();

      expect(
        client.cache.readQuery(req),
        isNull,
        reason: 'cancelling must roll back the optimistic data',
      );
    });
  });

  group('computeRequestKey', () {
    test('is stable across runs (not derived from String.hashCode)', () {
      // Persisted by HiveCache, so it must be the same in every process.
      // Two FNV-1a 32 passes over the document text (verified independently);
      // update only together with a persisted-cache version bump.
      expect(
        computeRequestKey(const _Query(_Vars('1'))),
        equals('Test:7903746e78392c7d:{"id":"1"}'),
      );
    });

    test('differs for different documents with the same operation name', () {
      expect(
        computeRequestKey(const _Query(_Vars('1'))),
        isNot(computeRequestKey(const _Mutation(_Vars('1')))),
      );
    });
  });
}
