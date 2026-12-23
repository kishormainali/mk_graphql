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

  group('a query write', () {
    const a = _Req('A');
    const b = _Req('B');

    Future<List<Object?>> watchA(_Json first, _Json second) async {
      final cache = InMemoryCache()..writeQuery(a, {'user': _user('1', first)});
      final seen = <Object?>[];
      cache.watchQuery(a).listen((d) => seen.add(d!['user']));
      cache.writeQuery(b, {'user': _user('1', second)});
      await pumpEventQueue();
      return seen;
    }

    test('reaches watchers of other queries showing the entity', () async {
      final seen = await watchA({'name': 'old'}, {'name': 'new'});
      expect(seen, [
        _user('1', {'name': 'new'}),
      ]);
    });

    test('stays silent when nothing changed', () async {
      expect(await watchA({'name': 'x'}, {'name': 'x'}), isEmpty);
    });

    test('emits once to its own watcher', () async {
      final cache = InMemoryCache();
      final seen = <Object?>[];
      cache.watchQuery(a).listen(seen.add);
      cache.writeQuery(a, {'user': _user('1', {})});
      await pumpEventQueue();
      expect(seen, hasLength(1));
    });

    test('keeps fields another query selected on an embedded object', () async {
      final seen = await watchA(
        {
          'address': {'__typename': 'Address', 'city': 'Oslo'},
        },
        {
          'address': {'__typename': 'Address', 'zip': '0150'},
        },
      );
      expect((seen.single as _Json)['address'], {
        '__typename': 'Address',
        'city': 'Oslo',
        'zip': '0150',
      });
    });

    test('replaces a JSON scalar instead of merging it', () async {
      final seen = await watchA(
        {
          'meta': {'a': 1},
        },
        {
          'meta': {'b': 2},
        },
      );
      expect((seen.single as _Json)['meta'], {'b': 2});
    });
  });

  group('eviction frees', () {
    const a = _Req('A');
    const b = _Req('B');
    late InMemoryCache cache;
    setUp(() => cache = InMemoryCache());

    test('entities no other query reaches', () async {
      cache
        ..writeQuery(a, {
          'user': _user('1', {'friend': _user('2', {})}),
        })
        ..writeQuery(b, {'user': _user('2', {})})
        ..evictQuery(a);
      await pumpEventQueue();
      expect(cache.exportAll().keys, hasLength(2));
      expect(cache.exportAll(), contains('User:2'));
    });

    test('mutation results, but not writeFragment records', () async {
      cache
        ..writeQuery(a, {'user': _user('1', {})})
        ..writeResult(b, {'user': _user('2', {})})
        ..writeFragment(
          id: 'User:3',
          data: _user('3', {'friend': _user('4', {})}),
        )
        ..writeFragment(id: 'Draft:1', data: {'text': 'hi'})
        ..evictQuery(a);
      await pumpEventQueue();
      expect(
        cache.exportAll().keys,
        unorderedEquals(['User:3', 'User:4', 'Draft:1']),
      );
    });

    test('circular entities', () async {
      cache
        ..writeQuery(a, _cyclic)
        ..evictQuery(a);
      await pumpEventQueue();
      expect(cache.exportAll(), isEmpty);
    });

    test('nothing an optimistic layer still overlays', () async {
      cache
        ..writeQuery(a, {
          'user': _user('1', {'bio': 'kept'}),
        })
        ..recordOptimistic(b, {
          'user': _user('1', {'name': 'x'}),
        })
        ..evictQuery(a);
      await pumpEventQueue();
      expect(cache.readQuery(b)!['user']['bio'], 'kept');
    });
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

    test('eviction frees entities on disk but keeps fragments written before '
        'the restart', () async {
      final first = await HiveCache.open(boxName: 'box');
      first
        ..writeQuery(const _Req('Q'), {'user': _user('1', {})})
        ..writeFragment(id: 'Draft:1', data: {'text': 'hi'});
      await pumpEventQueue();
      await first.close();

      final second = await HiveCache.open(boxName: 'box');
      second.evictQuery(const _Req('Q'));
      await pumpEventQueue();
      await second.close();

      final box = await Hive.openBox<Map>('box');
      expect(box.keys, contains('Draft:1'));
      expect(box.keys, isNot(contains('User:1')));
    });

    test(
      'a box from an older version keeps its unreferenced records',
      () async {
        final box = await Hive.openBox<Map>('box');
        await box.put('Draft:1', {'text': 'hi'});
        await box.close();

        final cache = await HiveCache.open(boxName: 'box');
        cache.writeQuery(const _Req('Q'), {'user': _user('1', {})});
        cache.evictQuery(const _Req('Q'));
        await pumpEventQueue();
        expect(cache.readFragment(id: 'Draft:1', fragmentName: 'F'), {
          'text': 'hi',
        });
        expect(cache.readFragment(id: 'User:1', fragmentName: 'F'), isNull);
      },
    );

    test('an eviction during a save still reaches the disk', () async {
      final cache = await HiveCache.open(boxName: 'box');
      cache.writeQuery(const _Req('Q'), {'user': _user('1', {})});
      // Let that save start, but not finish.
      await Future<void>.microtask(() {});
      cache.evictQuery(const _Req('Q'));
      // Real time for both to finish, so close() has nothing to cut short.
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await cache.close();

      final box = await Hive.openBox<Map>('box');
      expect(box.keys.where((k) => !'$k'.startsWith('__')), isEmpty);
    });

    test('close() finishes a save that has not run yet', () async {
      final cache = await HiveCache.open(boxName: 'box');
      cache.writeQuery(const _Req('Q'), {'user': _user('1', {})});
      await cache.close();

      final box = await Hive.openBox<Map>('box');
      expect(box.keys, contains('User:1'));
    });
  });
}
