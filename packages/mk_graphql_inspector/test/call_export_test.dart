import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gql/ast.dart' show OperationType;
import 'package:mk_graphql_inspector/mk_graphql_inspector.dart';

InspectedCall _call({
  String name = 'GetUser',
  String document = 'query GetUser(\$id: ID!) { user(id: \$id) { name } }',
  Map<String, Object?> variables = const {'id': '1'},
  Map<String, String> headers = const {'Authorization': '***'},
  Duration? duration = const Duration(milliseconds: 42),
  int? httpStatus = 200,
  List<InspectedEvent>? events,
  Object? data,
}) => InspectedCall(
  id: 7,
  operationName: name,
  operationType: OperationType.query,
  document: document,
  variables: variables,
  requestHeaders: headers,
  startedAt: DateTime.utc(2026, 1, 2, 3, 4, 5),
  duration: duration,
  status: InspectedStatus.ok,
  httpStatus: httpStatus,
  responseData: data,
  events: events,
);

String _body(String curl) {
  final start = curl.indexOf("--data-raw '") + "--data-raw '".length;
  return curl.substring(start, curl.lastIndexOf("'"));
}

void main() {
  group('toCurl', () {
    test('builds POST with headers and JSON body', () {
      final curl = toCurl(_call(), endpoint: 'https://api.test/graphql');
      expect(curl, startsWith("curl -X POST 'https://api.test/graphql'"));
      expect(curl, contains("-H 'Authorization: ***'"));
      expect(curl, contains("-H 'Content-Type: application/json'"));
      final body = jsonDecode(_body(curl)) as Map<String, dynamic>;
      expect(body['query'], contains('GetUser'));
      expect(body['variables'], {'id': '1'});
      expect(body['operationName'], 'GetUser');
    });

    test('adds Content-Type only when missing (case-insensitive)', () {
      final curl = toCurl(
        _call(headers: {'content-type': 'application/json'}),
        endpoint: 'https://a.test',
      );
      expect(curl, contains("-H 'content-type: application/json'"));
      expect(curl, isNot(contains('Content-Type')));
    });

    test('escapes single quotes in document, variable and header', () {
      final curl = toCurl(
        _call(
          document: "query { a(x: \"it's\") }",
          variables: {'v': "o'neil"},
          headers: {'X-Note': "it's"},
        ),
        endpoint: 'https://a.test',
      );
      expect(curl, contains("-H 'X-Note: it'\\''s'"));
      expect(curl, contains("o'\\''neil"));
      expect(curl, contains("it'\\''s"));
      // Undoing POSIX escaping yields valid JSON.
      final body = _body(curl).replaceAll("'\\''", "'");
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      expect(decoded['variables'], {'v': "o'neil"});
      expect(decoded['query'], contains("it's"));
    });

    test('scrubs endpoint secrets and escapes quotes', () {
      final curl = toCurl(
        _call(),
        endpoint: "https://a.test/g?token=abc&page=2&q=it's",
      );
      expect(curl, isNot(contains('abc')));
      expect(curl, contains('page=2'));
      expect(curl, contains("it'\\''s"));
    });

    test('skips invalid header names', () {
      final curl = toCurl(
        _call(headers: {'bad name\nX': 'y', 'X-Ok': '1'}),
        endpoint: 'https://a.test',
      );
      expect(curl, isNot(contains('bad name')));
      expect(curl, contains("-H 'X-Ok: 1'"));
    });

    test('omits operationName when empty and variables when empty', () {
      final curl = toCurl(
        _call(name: '', variables: {}),
        endpoint: 'https://a.test',
      );
      final body = jsonDecode(_body(curl)) as Map<String, dynamic>;
      expect(body.containsKey('operationName'), isFalse);
      expect(body.containsKey('variables'), isFalse);
      expect(body.containsKey('query'), isTrue);
    });

    test('contains no raw secret when captured through redaction', () {
      const r = InspectorRedaction();
      final call = _call(
        headers: r.headers({'Authorization': 'Bearer secret'}),
        variables: Map<String, Object?>.from(
          r.json({'password': 'hunter2'}) as Map,
        ),
      );
      final curl = toCurl(call, endpoint: 'https://a.test?token=secret');
      expect(curl, isNot(contains('Bearer secret')));
      expect(curl, isNot(contains('hunter2')));
      expect(curl, isNot(contains('=secret')));
    });
  });

  group('toCurl hardening', () {
    test('long endpoint is never truncated; secret masked, rest intact', () {
      final path = '/${List.filled(2000, 'a').join()}';
      final tail = List.filled(300, 'z').join();
      final curl = toCurl(
        _call(),
        endpoint: 'https://a.test$path?token=abc&page=2&tail=$tail',
      );
      expect(curl, isNot(contains('truncated')));
      expect(curl, isNot(contains('abc')));
      expect(curl, contains('https://a.test$path?token='));
      expect(curl, contains('&page=2&tail=$tail\''));
    });

    test('empty and short sensitive values that grow are not truncated', () {
      final empty = 'https://a.test/?${List.filled(40, 'token=').join('&')}';
      final out1 = toCurl(_call(), endpoint: empty);
      expect(out1, isNot(contains('truncated')));
      expect('token=***'.allMatches(out1).length, 40);

      final short =
          'https://a.test/p?${List.generate(60, (i) => 'token=a&k$i=v$i').join('&')}';
      final out2 = toCurl(_call(), endpoint: short);
      expect(out2, isNot(contains('truncated')));
      expect('token=***'.allMatches(out2).length, 60);
      expect(out2, isNot(contains('token=a')));
      for (var i = 0; i < 60; i++) {
        expect(out2, contains('&k$i=v$i'));
      }
    });

    test('control characters in header values become spaces', () {
      final curl = toCurl(
        _call(headers: {'X-A': 'a\r\nb\u0000c\u007fd'}),
        endpoint: 'https://a.test',
      );
      expect(curl, contains("-H 'X-A: a  b c d'"));
    });

    test('exact golden layout', () {
      final curl = toCurl(
        _call(
          document: '{ a }',
          variables: {'x': 1},
          headers: {'Authorization': '***'},
        ),
        endpoint: 'https://a.test/g',
      );
      expect(
        curl,
        "curl -X POST 'https://a.test/g' \\\n"
        "  -H 'Authorization: ***' \\\n"
        "  -H 'Content-Type: application/json' \\\n"
        '  --data-raw \'{"query":"{ a }","variables":{"x":1},'
        '"operationName":"GetUser"}\'',
      );
    });

    test('injection-style header names are skipped entirely', () {
      final curl = toCurl(
        _call(
          headers: {
            "X'q": '1',
            r'X-$(id)': '1',
            'X;y': '1',
            'X-Nl\n': '1',
            'X-Good': '1',
          },
        ),
        endpoint: 'https://a.test',
      );
      expect(curl, isNot(contains("X'q")));
      expect(curl, isNot(contains(r'$(id)')));
      expect(curl, isNot(contains('X;y')));
      expect(curl, isNot(contains('X-Nl')));
      expect(curl, contains("-H 'X-Good: 1'"));
    });

    test('dangerous values only appear inside single quotes', () {
      const nasty = "\$(id) `id` ! \n \u{1F600} '";
      final curl = toCurl(
        _call(document: 'q $nasty', variables: {'v': nasty}),
        endpoint: 'https://a.test',
      );
      // Walk the command, tracking quote state; the unquoted regions may
      // only contain whitespace, backslash continuations and plain tokens.
      var inQuote = false;
      final unquoted = StringBuffer();
      for (var i = 0; i < curl.length; i++) {
        final c = curl[i];
        if (!inQuote &&
            c == r'\' &&
            i + 1 < curl.length &&
            curl[i + 1] == "'") {
          i++; // escaped quote between '...' segments
        } else if (c == "'") {
          inQuote = !inQuote;
        } else if (!inQuote) {
          unquoted.write(c);
        }
      }
      expect(inQuote, isFalse);
      expect(unquoted.toString(), matches(RegExp(r'^[\w\s\\\-]*$')));
      expect(unquoted.toString(), isNot(contains(r'$')));
      expect(unquoted.toString(), isNot(contains('`')));
      expect(unquoted.toString(), isNot(contains('!')));
      expect(curl, contains("'\\''"));
    });
  });

  group('toJson', () {
    test('round-trips with expected keys', () {
      final out = toJson(
        _call(
          data: {'user': 'x'},
          events: [InspectedEvent(at: DateTime.utc(2026), data: 1)],
        ),
      );
      expect(out, contains('\n  "id": 7'));
      final m = jsonDecode(out) as Map<String, dynamic>;
      expect(m['id'], 7);
      expect(m['operationType'], 'query');
      expect(m['status'], 'ok');
      expect(m['startedAt'], '2026-01-02T03:04:05.000Z');
      expect(m['durationMs'], 42);
      expect(m['httpStatus'], 200);
      expect(m['responseData'], {'user': 'x'});
      expect(m['transportError'], isNull);
      expect(m.containsKey('transportError'), isTrue);
      expect((m['events'] as List).single['data'], 1);
      expect(m['requestHeaders'], {'Authorization': '***'});
    });

    test('does not throw on weird values', () {
      final cyc = <String, Object?>{};
      cyc['self'] = cyc;
      final out = toJson(
        _call(
          data: {'n': double.nan, 'i': double.infinity, 1: Object(), 'c': cyc},
          events: [InspectedEvent(at: DateTime.utc(2026), data: double.nan)],
        ),
      );
      final m = jsonDecode(out) as Map<String, dynamic>;
      expect((m['responseData'] as Map)['n'], 'NaN');
      expect((m['events'] as List).single['data'], 'NaN');
    });

    test('nulls for missing duration and httpStatus', () {
      final m =
          jsonDecode(toJson(_call(duration: null, httpStatus: null)))
              as Map<String, dynamic>;
      expect(m['durationMs'], isNull);
      expect(m['httpStatus'], isNull);
    });

    test('timestamps are emitted in UTC', () {
      final local = DateTime.fromMillisecondsSinceEpoch(0);
      final m =
          jsonDecode(toJson(_call(events: [InspectedEvent(at: local)])))
              as Map<String, dynamic>;
      expect(m['startedAt'], endsWith('Z'));
      expect((m['events'] as List).single['at'], '1970-01-01T00:00:00.000Z');
    });

    test('multiple self-references complete quickly without throwing', () {
      final cyc = <String, Object?>{};
      cyc['a'] = cyc;
      cyc['b'] = cyc;
      cyc['c'] = cyc;
      final sw = Stopwatch()..start();
      final m = jsonDecode(toJson(_call(data: cyc))) as Map<String, dynamic>;
      expect((m['responseData'] as Map)['a'], '<cycle>');
      expect(sw.elapsedMilliseconds, lessThan(2000));
    });
  });
}
