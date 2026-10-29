import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart' as dio;
import 'package:flutter_test/flutter_test.dart';
import 'package:gql_exec/gql_exec.dart' as gql;
import 'package:gql_link/gql_link.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:mk_graphql/mk_graphql.dart';

class _UserData {
  final Map<String, dynamic> user;
  const _UserData(this.user);
  String? get name => user['name'] as String?;
  Map<String, dynamic> toJson() => {'user': user};
}

class _Vars {
  final String id;
  const _Vars(this.id);
  Map<String, dynamic> toJson() => {'id': id};
}

/// One request class for query / mutation / subscription, told apart by
/// [kind] (which also picks the operation type in the document).
class _Req extends GraphQLRequest<_UserData, _Vars> {
  @override
  final _Vars variables;
  final String kind; // query | mutation | subscription
  _Req(this.kind, this.variables, {super.staleTime, super.fetchPolicy});

  @override
  String get document => '$kind $operationName { user { id name } }';

  @override
  String get operationName => 'Op_$kind';

  @override
  Map<String, dynamic> toJsonVars(_Vars vars) => vars.toJson();

  @override
  _UserData parseData(Map<String, dynamic> json) =>
      _UserData(Map<String, dynamic>.from(json['user'] as Map));

  @override
  _Req copyWithRequest({
    _Vars? variables,
    FetchPolicy? fetchPolicy,
    ErrorPolicy? errorPolicy,
    Map<String, String>? headers,
    dio.CancelToken? cancelToken,
    _UserData? optimisticResponse,
  }) => _Req(
    kind,
    variables ?? this.variables,
    staleTime: staleTime,
    fetchPolicy: fetchPolicy ?? this.fetchPolicy,
  );
}

/// Serves `user` payloads from [users] (id -> name) for queries, and for
/// mutations/subscriptions whatever [next] says.
class _ScriptedLink extends Link {
  final Map<String, String> users;
  Map<String, dynamic> Function(String kind, String id)? next;
  _ScriptedLink(this.users);

  @override
  Stream<gql.Response> request(gql.Request req, [NextLink? forward]) async* {
    final id = req.variables['id'] as String;
    final kind = req.operation.operationName!.split('_').last;
    final payload = kind == 'query'
        ? {'__typename': 'User', 'id': id, 'name': users[id]}
        : next!(kind, id);
    yield gql.Response(data: {'user': payload}, response: const {});
  }
}

Map<String, dynamic> _user(String id, String name) => {
  '__typename': 'User',
  'id': id,
  'name': name,
};

void main() {
  const fresh = Duration(hours: 1);

  late _ScriptedLink link;
  late GraphQLClient client;

  setUp(() {
    link = _ScriptedLink({'1': 'Old', '2': 'Other'});
    client = GraphQLClient.fromLink(
      link,
      defaultFetchPolicy: FetchPolicy.cacheFirst,
    );
  });

  /// Loads the query into the cache and returns what a watcher on it sees.
  Future<List<String?>> watch(String id) async {
    final req = _Req('query', _Vars(id), staleTime: fresh);
    await client.future(req);
    final seen = <String?>[];
    client.watchQuery(req).listen((d) => seen.add(d?.name));
    await pumpEventQueue();
    return seen;
  }

  test('a mutation result updates a watcher of another query', () async {
    final seen = await watch('1');
    expect(seen, ['Old']);

    link.next = (_, id) => _user(id, 'New');
    await client.future(_Req('mutation', const _Vars('1')));
    await pumpEventQueue();

    expect(seen.last, 'New');
  });

  test('a watcher of an unrelated entity does not emit', () async {
    final seen = await watch('2');
    final before = seen.length;

    link.next = (_, _) => _user('1', 'New');
    await client.future(_Req('mutation', const _Vars('1')));
    await pumpEventQueue();

    expect(seen.length, before);
  });

  test('a result that changes nothing does not emit', () async {
    final seen = await watch('1');
    final before = seen.length;

    link.next = (_, id) => _user(id, 'Old');
    await client.future(_Req('mutation', const _Vars('1')));
    await pumpEventQueue();

    expect(seen.length, before);
  });

  test('a subscription event updates a watcher', () async {
    final seen = await watch('1');

    link.next = (_, id) => _user(id, 'Pushed');
    await client.stream(_Req('subscription', const _Vars('1'))).first;
    await pumpEventQueue();

    expect(seen.last, 'Pushed');
  });

  test('a mutation result is not cached under its own request', () async {
    link.next = (_, id) => _user(id, 'New');
    final req = _Req('mutation', const _Vars('1'));
    await client.future(req);

    expect(client.cache.readQuery(req), isNull);
  });

  test('writeFragment notifies dependent watchers', () async {
    final seen = await watch('1');

    client.cache.writeFragment(id: 'User:1', data: _user('1', 'Frag'));
    await pumpEventQueue();

    expect(seen.last, 'Frag');
  });

  group('HiveCache', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('hive_result_test_');
      Hive.init(tempDir.path);
    });

    tearDown(() async {
      await Hive.deleteFromDisk();
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('persists entities written by writeResult', () async {
      final query = _Req('query', const _Vars('1'));
      final mutation = _Req('mutation', const _Vars('1'));

      final cache1 = await HiveCache.open(boxName: 'result_norm_test');
      cache1.writeQuery(query, _UserData(_user('1', 'Old')));
      cache1.writeResult(mutation, _UserData(_user('1', 'New')));
      await pumpEventQueue();
      await cache1.close();

      final cache2 = await HiveCache.open(boxName: 'result_norm_test');
      expect(cache2.readQuery(query)?.name, 'New');
      await cache2.close();
    });
  });
}
