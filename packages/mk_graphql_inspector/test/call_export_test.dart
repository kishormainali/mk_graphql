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
  });
}
