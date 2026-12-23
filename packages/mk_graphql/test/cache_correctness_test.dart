import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:mk_graphql/mk_graphql.dart';

typedef _Json = Map<String, dynamic>;

class _Req extends GraphQLRequest<_Json, _Json> {
  const _Req(this.operationName);
  @override
  final String operationName;
  @override
  _Json get variables => const {};
  @override
  String get document => 'query $operationName { x }';
  @override
  _Json toJsonVars(_Json vars) => vars;
  @override
  _Json parseData(_Json json) => json;
  @override
  _Req copyWithRequest({
    _Json? variables,
    FetchPolicy? fetchPolicy,
    ErrorPolicy? errorPolicy,
    Map<String, String>? headers,
    CancelToken? cancelToken,
    _Json? optimisticResponse,
  }) => _Req(operationName);
}

_Json _user(String id, _Json fields) => {
  '__typename': 'User',
  'id': id,
  ...fields,
};

final _cyclic = {
  'user': _user('1', {
    'friend': _user('2', {'friend': _user('1', {})}),
  }),
};

void main() {
  group('optimistic entities', () {
    const query = _Req('Q');
    const mutation = _Req('M');
    late InMemoryCache cache;

    setUp(() {
      cache = InMemoryCache()
        ..writeQuery(query, {
          'user': _user('1', {'name': 'real', 'bio': 'kept'}),
        });
    });

    void record() => cache.recordOptimistic(mutation, {
      'user': _user('1', {'name': 'optimistic'}),
    });

    test('overlay other queries, then roll back completely', () {
      record();
      expect(cache.readQuery(query)!['user'], {
        '__typename': 'User',
        'id': '1',
        'name': 'optimistic',
        'bio': 'kept',
      });

      cache.removeOptimistic(mutation.requestId);
      expect(cache.readQuery(query)!['user']['name'], 'real');
    });

    test('never reach the exported (persisted) store', () {
      record();
      expect(cache.exportAll()['User:1']!['name'], 'real');
    });

    test('notify watchers when recorded and when removed', () async {
      final names = <Object?>[];
      cache.watchQuery(query).listen((d) => names.add(d!['user']['name']));
      record();
      cache.removeOptimistic(mutation.requestId);
      await pumpEventQueue();
      expect(names, ['optimistic', 'real']);
    });

    test('a write under the layer surfaces once the layer is gone', () async {
      final names = <Object?>[];
      cache.watchQuery(query).listen((d) => names.add(d!['user']['name']));
      record();
      cache.writeResult(mutation, {
        'user': _user('1', {'name': 'server'}),
      });
      cache.removeOptimistic(mutation.requestId);
      await pumpEventQueue();
      expect(names, ['optimistic', 'server']);
    });

    test('a watcher with nothing underneath gets null on rollback', () async {
      final seen = <Object?>[];
      cache.watchQuery(mutation).listen((d) => seen.add(d?['user']['name']));
      record();
      cache.removeOptimistic(mutation.requestId);
      await pumpEventQueue();
      expect(seen, ['optimistic', null]);
    });
  });

  test('circular entities read as a miss', () {
    final cache = InMemoryCache()..writeQuery(const _Req('Q'), _cyclic);
    expect(cache.readQuery(const _Req('Q')), isNull);
    expect(cache.readFragment(id: 'User:1', fragmentName: 'F'), isNull);
  });

  test('an entity repeated without a cycle still reads', () {
    final data = {
      'a': _user('1', {'name': 'x'}),
      'b': _user('1', {'name': 'x'}),
    };
    final cache = InMemoryCache()..writeQuery(const _Req('Q'), data);
    expect(cache.readQuery(const _Req('Q')), data);
  });

  group('HiveCache reopen', () {
    late Directory dir;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('cache_correctness_');
      Hive.init(dir.path);
    });
    tearDown(() async {
      await Hive.close();
      dir.deleteSync(recursive: true);
    });

    Future<HiveCache> reopenWith(_Json data) async {
      final cache = await HiveCache.open(boxName: 'box');
      cache.writeQuery(const _Req('Q'), data);
      await pumpEventQueue();
      await cache.close();
      return HiveCache.open(boxName: 'box');
    }

    test('survives circular entities and still finds them by type', () async {
      final cache = await reopenWith(_cyclic);
      expect(cache.readQuery(const _Req('Q')), isNull);
      expect(cache.matchingQueryKeys(types: ['User']), hasLength(1));
    });

    test('resolves refs nested in a plain object', () async {
      final data = {
        'users': {
          'nodes': [
            _user('1', {'name': 'x'}),
          ],
        },
      };
      final cache = await reopenWith(data);
      final read = cache.readQuery(const _Req('Q'));
      expect(read, data);
      expect(read!['users'], isA<_Json>());
      expect(cache.matchingQueryKeys(types: ['User']), hasLength(1));
    });
  });
}
