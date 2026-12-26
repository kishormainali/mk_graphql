import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:mk_graphql/mk_graphql.dart';

typedef _Json = Map<String, dynamic>;

class _Q extends GraphQLRequest<_Json, _Json> {
  const _Q(this.document, {this.operationName = 'Q', this.parse});
  @override
  final String document;
  @override
  final String operationName;
  final _Json Function(_Json)? parse;
  @override
  _Json get variables => const {};
  @override
  _Json toJsonVars(_Json vars) => vars;
  @override
  _Json parseData(_Json json) => parse?.call(json) ?? json;
  @override
  _Q copyWithRequest({
    _Json? variables,
    FetchPolicy? fetchPolicy,
    ErrorPolicy? errorPolicy,
    Map<String, String>? headers,
    CancelToken? cancelToken,
    _Json? optimisticResponse,
  }) => _Q(document, operationName: operationName, parse: parse);
}

_Json _user(String id, _Json fields) => {
  '__typename': 'User',
  'id': id,
  ...fields,
};

_Json _post(String id, _Json fields) => {
  '__typename': 'Post',
  'id': id,
  ...fields,
};

final _loop = {
  'user': _user('1', {
    'name': 'Ada',
    'posts': [
      _post('9', {
        'title': 'Hi',
        'author': _user('1', {'name': 'Ada'}),
      }),
    ],
  }),
};

const _loopQuery =
    'query Q { user { id name posts { id title author { id name } } } }';

void main() {
  test('looping data is served', () {
    final cache = InMemoryCache()..writeQuery(const _Q(_loopQuery), _loop);
    expect(cache.readQuery(const _Q(_loopQuery)), _loop);
  });

  test('looping data does not block other queries', () {
    const other = _Q(
      'query Other { user { id name } }',
      operationName: 'Other',
    );
    final cache = InMemoryCache()
      ..writeQuery(other, {
        'user': _user('1', {'name': 'Ada'}),
      })
      ..writeQuery(const _Q(_loopQuery), _loop);
    expect(cache.readQuery(other), {
      'user': _user('1', {'name': 'Ada'}),
    });
  });

  test('looping data is served after a Hive reopen', () async {
    final dir = Directory.systemTemp.createTempSync('selection_read_');
    Hive.init(dir.path);
    addTearDown(() async {
      await Hive.close();
      dir.deleteSync(recursive: true);
    });
    final first = await HiveCache.open(boxName: 'box');
    first.writeQuery(const _Q(_loopQuery), _loop);
    await pumpEventQueue();
    await first.close();

    final cache = await HiveCache.open(boxName: 'box');
    expect(cache.readQuery(const _Q(_loopQuery)), _loop);
  });

  test('several fragments on one object combine sub-selections', () {
    const q = _Q(
      'query Q { user { ...A ... on User { friend { name } } } } '
      'fragment A on User { id friend { id } }',
    );
    final data = {
      'user': _user('1', {
        'friend': _user('2', {'name': 'Bo'}),
      }),
    };
    final cache = InMemoryCache()..writeQuery(q, data);
    expect(cache.readQuery(q), data);
  });

  test('aliases select by response key', () {
    const q = _Q('query Q { a: user(id: 1) { id } b: user(id: 2) { id } }');
    final data = {'a': _user('1', {}), 'b': _user('2', {})};
    final cache = InMemoryCache()..writeQuery(q, data);
    expect(cache.readQuery(q), data);
  });

  test('an alias made by the generator finds the plain name', () {
    // Models of schema operations write `name__Org` back as `name`.
    const q = _Q('query Q { owner { id name__Org: name } }');
    final data = {
      'owner': {'__typename': 'Org', 'id': '1', 'name': 'Acme'},
    };
    final cache = InMemoryCache()..writeQuery(q, data);
    expect(cache.readQuery(q), data);
  });

  test('the alias selection wins over the plain one', () {
    const q = _Q(
      'query Q { owner { ... on Org { items__Org: items { name } } '
      '... on User { items { title } } } }',
    );
    final data = {
      'owner': {
        '__typename': 'Org',
        'items': [
          {'__typename': 'Repo', 'name': 'a'},
        ],
      },
    };
    final cache = InMemoryCache()..writeQuery(q, data);
    expect(cache.readQuery(q), data);
  });

  test('the operation is chosen by name', () {
    const q = _Q('query Other { user { id } } query Q { user { id name } }');
    final data = {
      'user': _user('1', {'name': 'Ada'}),
    };
    final cache = InMemoryCache()..writeQuery(q, data);
    expect(cache.readQuery(q), data);
  });

  test('a field without sub-fields is returned as stored', () {
    const q = _Q('query Q { settings }');
    final data = {
      'settings': {
        'theme': {'dark': true},
      },
    };
    final cache = InMemoryCache()..writeQuery(q, data);
    expect(cache.readQuery(q), data);
  });

  test('a root stored as a reference is read by selection', () {
    const q = _Q(
      'query Q { id user { id name posts { id title author { id name } } } }',
    );
    final data = {'__typename': 'Query', 'id': 'root', ..._loop};
    final cache = InMemoryCache()..writeQuery(q, data);
    expect(cache.readQuery(q), data);
  });

  test('data that does not match its document falls back to a full read', () {
    const q = _Q('query Q { x }');
    final data = {
      'user': _user('1', {'name': 'Ada'}),
    };
    final cache = InMemoryCache()..writeQuery(q, data);
    expect(cache.readQuery(q), data);
  });

  test('a document that cannot be parsed falls back to a full read', () {
    const q = _Q('not graphql');
    final cache = InMemoryCache()..writeQuery(q, {'x': 1});
    expect(cache.readQuery(q), {'x': 1});
  });

  test('a missing required field is a miss', () {
    // The inner User:2 was cached without a name.
    const small = _Q(
      'query Small { user { friend { id } } }',
      operationName: 'Small',
    );
    final big = _Q(
      'query Q { user { friend { id name } } }',
      parse: (json) => {'n': json['user']['friend']['name'] as String},
    );
    final data = {
      'user': _user('1', {'friend': _user('2', {})}),
    };
    final cache = InMemoryCache()
      ..writeQuery(big, data)
      ..writeQuery(small, data);
    expect(cache.readQuery(big), isNull);
  });

  test('a watcher ignores records its query does not select', () async {
    const q = _Q('query Q { user { id name } }');
    final cache = InMemoryCache()
      ..writeQuery(q, {
        'user': _user('1', {'name': 'Ada'}),
      });
    final seen = <Object?>[];
    final sub = cache.watchQuery(q).listen(seen.add);
    cache
      ..writeQuery(const _Q(_loopQuery), _loop)
      ..writeFragment(id: 'Post:9', data: {'title': 'Changed'});
    await pumpEventQueue();
    expect(seen, isEmpty);
    await sub.cancel();
  });
}
