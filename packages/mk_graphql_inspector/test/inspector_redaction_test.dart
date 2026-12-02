import 'dart:collection';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mk_graphql_inspector/mk_graphql_inspector.dart';

class _Opaque {
  @override
  String toString() => 'opaque!';
}

void main() {
  const r = InspectorRedaction();

  group('text quoted values with escapes', () {
    test('escaped quote inside the value does not leak the tail', () {
      final out = r.text(r'{"password":"ab\"cd"}');
      expect(out, isNot(contains('ab')));
      expect(out, isNot(contains('cd')));
      expect(out, r'{"password":"***"}');
    });

    test('unescaped form still masks the whole value', () {
      expect(r.text('{"password":"abcd","x":1}'), '{"password":"***","x":1}');
    });

    test('value ending in an escaped backslash closes correctly', () {
      final out = r.text(r'{"password":"ab\\","x":1}');
      expect(out, r'{"password":"***","x":1}');
    });

    test('unterminated quote is masked to the end', () {
      final out = r.text('{"password":"abcd');
      expect(out, isNot(contains('abcd')));
      expect(out, endsWith(r.mask));
    });

    test('trailing lone backslash does not throw', () {
      final out = r.text(r'{"password":"abc\');
      expect(out, isNot(contains('abc')));
    });

    test('1 MB adversarial input stays fast', () {
      final input = '{"password":"${r'\"' * 500000}';
      final sw = Stopwatch()..start();
      final out = r.text(input, maxLength: null);
      sw.stop();
      expect(out, isNot(contains(r'\"\"')));
      expect(sw.elapsedMilliseconds, lessThan(3000));
    });
  });

  group('text maxLength', () {
    test('null never truncates a huge scrubbed string', () {
      final input = 'x' * 100000 + ' Bearer abc';
      final out = r.text(input, maxLength: null);
      expect(out.length, greaterThan(100000));
      expect(out, isNot(contains(InspectorRedaction.truncationMarker)));
      expect(out, isNot(contains('abc')));
    });

    test('default still truncates at 1000', () {
      final out = r.text('y' * 5000);
      expect(out, endsWith(InspectorRedaction.truncationMarker));
      expect(out.length, 1000 + InspectorRedaction.truncationMarker.length);
    });
  });

  group('text', () {
    test('masks Bearer and Basic credentials', () {
      final out = r.text('Authorization: Bearer abc.def GET x Basic dXNlcjpw');
      expect(out, isNot(contains('abc.def')));
      expect(out, isNot(contains('dXNlcjpw')));
    });

    test('masks url query token but keeps other params', () {
      final out = r.text('wss://host/graphql?token=abc&page=2');
      expect(out, isNot(contains('abc')));
      expect(out, contains('page=2'));
      expect(out, contains('token='));
    });

    test('strips url userinfo', () {
      final out = r.text('failed https://user:pass@host.com/x?y=1');
      expect(out, isNot(contains('user')));
      expect(out, isNot(contains('pass')));
      expect(out, contains('host.com/x?y=1'));
    });

    test('masks JWT-looking tokens', () {
      final out = r.text(
        'Invalid token eyJhbGciOiJI.eyJzdWIiOiIx.SflKxwRJ end',
      );
      expect(out, isNot(contains('eyJ')));
      expect(out, contains('end'));
    });

    test('masks quoted json-ish pairs', () {
      final out = r.text('{"password":"x y", "user":"bob", "api_key": z}');
      expect(out, isNot(contains('x y')));
      expect(out, isNot(contains(': z')));
      expect(out, contains('bob'));
      final esc = r.text(r'{\"password\":\"hush\"}');
      expect(esc, isNot(contains('hush')));
    });

    test('masks key=value and key: value', () {
      final out = r.text('password=abc; secret: def, x=1');
      expect(out, isNot(contains('abc')));
      expect(out, isNot(contains('def')));
      expect(out, contains('x=1'));
    });

    test('truncates after scrubbing; secret at the cut never appears', () {
      final input = '${'a' * 990} token=supersecretvalue tail';
      final out = r.text(input);
      expect(out, isNot(contains('supers')));
      expect(out, endsWith(InspectorRedaction.truncationMarker));
      expect(out.length, 1000 + InspectorRedaction.truncationMarker.length);
      expect(r.text('short'), 'short');
    });

    test('is linear on adversarial input', () {
      final sw = Stopwatch()..start();
      r.text('a=' * 500000);
      r.text(' ' * 1000000);
      r.text('Bearer ${' ' * 1000000}');
      r.text('"' * 500000);
      r.text('eyJ${'a' * 1000000}');
      r.text('a:' * 500000);
      expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
    });
  });

  group('headers', () {
    test('masks default names case-insensitively', () {
      final out = r.headers({
        'Authorization': 'Bearer x',
        'COOKIE': 'a=b',
        'Set-Cookie': 'c=d',
        'Accept': 'json',
      });
      expect(out, {
        'Authorization': '***',
        'COOKIE': '***',
        'Set-Cookie': '***',
        'Accept': 'json',
      });
    });

    test('returns a new map, input untouched', () {
      final input = {'authorization': 'secret'};
      final out = r.headers(input);
      expect(identical(out, input), isFalse);
      expect(input['authorization'], 'secret');
    });

    test('custom names and mask honored', () {
      const c = InspectorRedaction(headerNames: {'x-key'}, mask: '[hidden]');
      expect(c.headers({'X-Key': '1', 'Accept': 'a'}), {
        'X-Key': '[hidden]',
        'Accept': 'a',
      });
    });
  });

  group('json', () {
    test('masks nested maps and lists, key match case-insensitive', () {
      final out = r.json({
        'user': {'accessToken': 'abc', 'name': 'n'},
        'items': [
          {'password': 'p', 'ok': 1},
          {'API_KEY': 'k'},
        ],
      });
      expect(out, {
        'user': {'accessToken': '***', 'name': 'n'},
        'items': [
          {'password': '***', 'ok': 1},
          {'API_KEY': '***'},
        ],
      });
    });

    test('does not mutate input and returns deep copy', () {
      final inner = {'token': 't'};
      final input = {
        'a': [inner],
      };
      final out = r.json(input) as Map;
      expect(inner['token'], 't');
      expect(identical((out['a'] as List).first, inner), isFalse);
    });

    test('empty string masked, null stays null', () {
      expect(r.json({'password': '', 'token': null}), {
        'password': '***',
        'token': null,
      });
    });

    test('non-encodable values become strings without throwing', () {
      final out =
          r.json({
                'o': _Opaque(),
                'b': Uint8List.fromList([1, 2]),
                's': const Stream<int>.empty(),
                'd': DateTime.utc(2020),
                'n': 1,
                'x': true,
              })
              as Map;
      expect(out['o'], 'opaque!');
      expect(out['b'], isA<String>());
      expect(out['s'], isA<String>());
      expect(out['d'], isA<String>());
      expect(out['n'], 1);
      expect(out['x'], true);
    });

    test('non-String keys handled', () {
      expect(r.json({1: 'a', 'token': 'x'}), {'1': 'a', 'token': '***'});
    });

    test('cycles do not hang', () {
      final m = <String, Object?>{};
      m['self'] = m;
      expect(() => r.json(m), returnsNormally);
    });

    test('custom fragments', () {
      const c = InspectorRedaction(keyFragments: {'ssn'});
      expect(c.json({'userSSN': '1', 'password': 'p'}), {
        'userSSN': '***',
        'password': 'p',
      });
    });
  });

  group('document', () {
    test('masks inline string literal', () {
      final out = r.document(
        'mutation { login(password: "hunter2", user: "bob") { id } }',
      );
      expect(out, isNot(contains('hunter2')));
      expect(out, contains('password: "***"'));
      expect(out, contains('user: "bob"'));
    });

    test('masks nested object field literal', () {
      final out = r.document(
        'mutation { m(input: {name: "n", accessToken: "abc", age: 3}) { id } }',
      );
      expect(out, isNot(contains('abc')));
      expect(out, contains('accessToken: "***"'));
      expect(out, contains('name: "n"'));
    });

    test('masks number and block string literals', () {
      final out = r.document('{ f(secret: 12345, apiKey: """k""", x: 7) }');
      expect(out, isNot(contains('12345')));
      expect(out, isNot(contains('"""k"""')));
      expect(out, contains('x: 7'));
    });

    test('variable references stay', () {
      const doc =
          r'mutation($password: String!) { login(password: $password) }';
      expect(r.document(doc), doc);
    });

    test('unterminated document still masks the literal', () {
      final out = r.document('mutation { login(password: "x" ');
      expect(out, isNot(contains('"x"')));
      expect(out, contains('password: "***"'));
    });

    test('string containing fragment text not treated as key', () {
      const doc = '{ f(a: "password: \\"z\\"") }';
      expect(r.document(doc), doc);
    });

    test('no secrets returns original string', () {
      const doc = '{  user(id: 1)   { name } }';
      expect(r.document(doc), doc);
    });
  });

  group('fix round 1', () {
    test('header names use fragments and normalisation', () {
      final out = r.headers({
        'Proxy-Authorization': 'a',
        'X-Auth-Token': 'b',
        'X-CSRF-Token': 'c',
        'X-Api-Key': 'd',
        'x_api_key': 'e',
        'Content-Type': 'application/json',
      });
      expect(out['Proxy-Authorization'], '***');
      expect(out['X-Auth-Token'], '***');
      expect(out['X-CSRF-Token'], '***');
      expect(out['X-Api-Key'], '***');
      expect(out['x_api_key'], '***');
      expect(out['Content-Type'], 'application/json');
    });

    test('json key normalisation', () {
      expect(r.json({'api-key': 'a', 'API_KEY': 'b', 'accessToken': 'c'}), {
        'api-key': '***',
        'API_KEY': '***',
        'accessToken': '***',
      });
    });

    test('sets, lazy iterables, entries and MapEntry are masked', () {
      final m = {'token': 't', 'ok': 1};
      expect(
        r.json({
          {'password': 'p'},
        }),
        [
          {'password': '***'},
        ],
      );
      expect(r.json(m.values), ['t', 1]);
      expect(r.json(m.entries), [
        {'token': '***'},
        {'ok': 1},
      ]);
      expect(r.json([1, 2].map((e) => {'secret': e})), [
        {'secret': '***'},
        {'secret': '***'},
      ]);
      expect(
        r.json([
          [
            {'token': 'x'},
          ],
        ]),
        [
          [
            {'token': '***'},
          ],
        ],
      );
      expect(r.json(const MapEntry('token', 'x')), {'token': '***'});
    });

    test('3-way fan-out cycle completes quickly with placeholders', () {
      final m = <String, Object?>{};
      m['a'] = m;
      m['b'] = m;
      m['c'] = m;
      final sw = Stopwatch()..start();
      final out = r.json(m) as Map;
      expect(sw.elapsedMilliseconds, lessThan(2000));
      expect(out['a'], '<cycle>');
    });

    test('very wide map completes quickly and is size capped', () {
      final wide = {for (var i = 0; i < 200000; i++) 'k$i': i};
      final sw = Stopwatch()..start();
      final out = r.json(wide) as Map;
      expect(sw.elapsedMilliseconds, lessThan(3000));
      expect(out.values.contains('<size limit exceeded>'), isTrue);
    });

    test('depth cap', () {
      Object? deep = 'leaf';
      for (var i = 0; i < 40; i++) {
        deep = [deep];
      }
      expect(jsonEncode(r.json(deep)), contains('max depth'));
    });

    test('non-finite doubles are encodable', () {
      final out = r.json([double.nan, double.infinity, 1.5]);
      expect(out, ['NaN', 'Infinity', 1.5]);
      expect(() => jsonEncode(out), returnsNormally);
    });

    test('mask with quote/backslash keeps document valid', () {
      const c = InspectorRedaction(mask: r'a"b\c');
      final out = c.document('{ f(password: "x") }');
      expect(out, r'{ f(password: "a\"b\\c") }');
    });

    test('variable definition defaults are masked', () {
      final out = r.document(
        r'query($password: String = "hunter2", $tokenList: [String!]! = ["a"], '
        r'$token: String! = "x", $limit: Int = 5) { f }',
      );
      expect(out, isNot(contains('hunter2')));
      expect(out, isNot(contains('"a"')));
      expect(out, contains(r'$password: String = "***"'));
      expect(out, contains(r'$token: String! = "***"'));
      expect(out, contains(r'$limit: Int = 5'));
    });

    test('sensitive list-typed variable default masked', () {
      final out = r.document(r'query($tokens: [String!]! = ["a", "b"]) { f }');
      expect(out, contains(r'$tokens: [String!]! = "***"'));
    });

    test('comment text is not an argument; comment before value masked', () {
      const c = '# password: "x"\n{ f(a: 1) }';
      expect(r.document(c), c);
      final out = r.document('{ f(password: # c\n "x") }');
      expect(out, isNot(contains('"x"')));
      expect(out, contains('"***"'));
    });

    test('masked object containing } in a comment is fully masked', () {
      final out = r.document('{ f(token: {a: 1 # }\n, b: "zz"}) }');
      expect(out, isNot(contains('zz')));
    });

    test('aliases', () {
      const doc = '{ pw: password  token: user { id } }';
      expect(r.document(doc), doc);
      expect(
        r.document('{ token: user(password: "x") { id } }'),
        '{ token: user(password: "***") { id } }',
      );
    });

    test('directive arguments', () {
      final out = r.document('{ f @auth(token: "x", scope: "s") }');
      expect(out, '{ f @auth(token: "***", scope: "s") }');
    });

    test('number forms and lists', () {
      final out = r.document(
        '{ f(secret: -12, token: 1.5e10, password: [1, "a"], apiKey: 0.5) }',
      );
      expect(
        out,
        '{ f(secret: "***", token: "***", password: "***", apiKey: "***") }',
      );
    });

    test('scanner never throws on random garbage', () {
      final rnd = Random(7);
      const chars = r'"\#${}[]():,!= tpasword\n"""';
      for (var n = 0; n < 3000; n++) {
        final doc = String.fromCharCodes([
          for (var i = 0; i < rnd.nextInt(40); i++)
            chars.codeUnitAt(rnd.nextInt(chars.length)),
        ]);
        expect(() => r.document('password: $doc token:$doc'), returnsNormally);
      }
    });
  });

  group('node budget bounds iteration', () {
    Iterable<int> forever() sync* {
      var i = 0;
      while (true) {
        yield i++;
      }
    }

    Iterable<Object?> nulls() sync* {
      while (true) {
        yield null;
      }
    }

    test('finite iterable above budget is truncated with marker', () {
      final out = r.json(Iterable<int>.generate(10000000)) as List;
      expect(out.length, lessThanOrEqualTo(InspectorRedaction.maxNodes + 1));
      expect(out.last, '<size limit exceeded>');
    });

    test('unbounded iterable terminates', () {
      final out = r.json(forever()) as List;
      expect(out.last, '<size limit exceeded>');
    });

    test('unbounded iterable of nulls terminates', () {
      final out = r.json(nulls()) as List;
      expect(out.last, '<size limit exceeded>');
    });

    test('map with unbounded lazy entries terminates', () {
      final out = r.json(_InfiniteMap()) as Map;
      expect(out['<truncated>'], '<size limit exceeded>');
    });

    test('budget is shared across the whole call', () {
      final medium = [
        for (var i = 0; i < 1000; i++) List<int>.generate(1000, (j) => j),
      ];
      final out = r.json(medium) as List;
      var total = 0;
      for (final l in out) {
        if (l is List) total += l.length;
      }
      expect(total, lessThanOrEqualTo(InspectorRedaction.maxNodes + 1000));
    });

    test('payload below budget is copied completely and unchanged', () {
      final payload = {
        'list': List<int>.generate(1000, (i) => i),
        'nested': [
          for (var i = 0; i < 100; i++) {'id': i, 'name': 'n$i', 'n': null},
        ],
      };
      expect(r.json(payload), payload);
    });
  });
}

class _InfiniteMap extends MapBase<String, Object?> {
  @override
  Iterable<MapEntry<String, Object?>> get entries sync* {
    var i = 0;
    while (true) {
      yield MapEntry('k${i++}', i);
    }
  }

  @override
  Object? operator [](Object? key) => null;
  @override
  void operator []=(String key, Object? value) {}
  @override
  void clear() {}
  @override
  Iterable<String> get keys => const [];
  @override
  Object? remove(Object? key) => null;
}
