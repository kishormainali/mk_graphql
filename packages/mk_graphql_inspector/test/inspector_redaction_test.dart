import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mk_graphql_inspector/mk_graphql_inspector.dart';

class _Opaque {
  @override
  String toString() => 'opaque!';
}

void main() {
  const r = InspectorRedaction();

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
      expect(c.headers({'X-Key': '1', 'Authorization': 'a'}), {
        'X-Key': '[hidden]',
        'Authorization': 'a',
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

    test('unparsable document does not throw and masks', () {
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
}
