import 'package:dio/dio.dart' as dio;
import 'package:flutter_test/flutter_test.dart';
import 'package:mk_graphql/mk_graphql.dart';

class _Data {
  final Map<String, dynamic> thing;
  const _Data(this.thing);
  Map<String, dynamic> toJson() => {'thing': thing};
}

class _Req extends GraphQLRequest<_Data, Map<String, dynamic>> {
  @override
  final Map<String, dynamic> variables;
  @override
  final String operationName;
  const _Req(this.operationName, [this.variables = const {}]);

  @override
  String get document => 'query $operationName { thing { id } }';

  @override
  Map<String, dynamic> toJsonVars(Map<String, dynamic> vars) => vars;

  @override
  _Data parseData(Map<String, dynamic> json) =>
      _Data(Map<String, dynamic>.from(json['thing'] as Map));

  @override
  _Req copyWithRequest({
    Map<String, dynamic>? variables,
    FetchPolicy? fetchPolicy,
    ErrorPolicy? errorPolicy,
    Map<String, String>? headers,
    dio.CancelToken? cancelToken,
    _Data? optimisticResponse,
  }) => _Req(operationName, variables ?? this.variables);
}

_Data _thing(String typename) => _Data({'__typename': typename, 'id': '1'});

void main() {
  late InMemoryCache cache;
  setUp(() => cache = InMemoryCache());

  test('rewriting a query with a different type drops the old type match', () {
    const req = _Req('Things');
    cache.writeQuery(req, _thing('User'));
    expect(cache.matchingQueryKeys(types: ['User']), hasLength(1));

    cache.writeQuery(req, _thing('Admin'));

    expect(cache.matchingQueryKeys(types: ['User']), isEmpty);
    expect(cache.matchingQueryKeys(types: ['Admin']), hasLength(1));
  });

  test('evicting a query removes it from both name and type matches', () {
    const req = _Req('Things');
    cache.writeQuery(req, _thing('User'));

    cache.evictQuery(req);

    expect(cache.matchingQueryKeys(operationNames: ['Things']), isEmpty);
    expect(cache.matchingQueryKeys(types: ['User']), isEmpty);
  });

  test('clear removes every name and type match', () {
    cache.writeQuery(const _Req('Things'), _thing('User'));

    cache.clear();

    expect(cache.matchingQueryKeys(operationNames: ['Things']), isEmpty);
    expect(cache.matchingQueryKeys(types: ['User']), isEmpty);
  });

  test('an operation name matches exactly, not as a prefix', () {
    cache.writeQuery(const _Req('Things'), _thing('User'));
    cache.writeQuery(const _Req('ThingsExtra'), _thing('User'));

    expect(cache.matchingQueryKeys(operationNames: ['Things']), hasLength(1));
  });

  test('each variable set of one operation is matched separately', () {
    cache.writeQuery(const _Req('Things', {'a': 1}), _thing('User'));
    cache.writeQuery(const _Req('Things', {'a': 2}), _thing('User'));

    expect(cache.matchingQueryKeys(operationNames: ['Things']), hasLength(2));
    expect(cache.matchingQueryKeys(types: ['User']), hasLength(2));
  });
}
