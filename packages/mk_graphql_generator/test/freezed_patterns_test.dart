import 'package:build/build.dart';
import 'package:mk_graphql_generator/src/cache/generator_cache.dart';
import 'package:mk_graphql_generator/src/config/builder_options.dart';
import 'package:mk_graphql_generator/src/generator/orchestrator/generator_orchestrator.dart';
import 'package:test/test.dart';

/// One of every kind of freezed class the generator writes.
const _schema = '''
  enum Role { ADMIN }
  input Filter { role: Role }
  type User { id: ID! role: Role }
  type Bot { id: ID! }
  union Actor = User | Bot
  type Query { user(filter: Filter): User actor: Actor }
  type Mutation { rename(id: ID!): User }
  type Subscription { ticks: Int! }
''';

const _operations = r'''
  query GetUser($filter: Filter) { user(filter: $filter) { ...Bits } }
  query GetActor { actor { ... on User { id role } ... on Bot { id } } }
  mutation Rename($id: ID!) { rename(id: $id) { id } }
  subscription Ticks { ticks }
  fragment Bits on User { id role }
''';

// Classes with `explicitNulls` have a `toJson` of their own.
final _trimmed = RegExp(r'@Freezed\(\s*(toJson: false,\s*)?'
    r'map: FreezedMapOptions\.none,\s*when: FreezedWhenOptions\.none,?\s*\)');

/// Every Dart file generated for the schema and for the operations file.
Future<String> _generate({bool? freezedPatterns}) async {
  final code = StringBuffer();
  for (final (path, content) in [
    ('lib/schema.graphql', _schema),
    ('lib/ops.graphql', _operations),
  ]) {
    final bundle = await GeneratorOrchestrator.generateForGraphQLFile(
      content: content,
      inputPath: path,
      schemaPath: 'lib/schema.graphql',
      schemaContent: path == 'lib/schema.graphql' ? null : _schema,
      freezedPatterns: freezedPatterns ?? false,
      useCache: false,
    );
    bundle.files.values.forEach(code.writeln);
  }
  return code.toString();
}

int _count(Pattern pattern, String code) => pattern.allMatches(code).length;

void main() {
  group('freezed pattern methods', () {
    test('are turned off on every generated class by default', () async {
      final code = await _generate();

      final classes =
          _count(RegExp(r'^abstract class ', multiLine: true), code);
      // Inputs, schema models, and Vars/Model/Req of both kinds of operation.
      expect(classes, greaterThan(20));
      expect(_count(_trimmed, code), classes);
      expect(code, isNot(contains(RegExp(r'@freezed\b'))));
    });

    test('are left to freezed when freezed_patterns is on', () async {
      final code = await _generate(freezedPatterns: true);

      final classes =
          _count(RegExp(r'^abstract class ', multiLine: true), code);
      expect(
          _count(
              RegExp(r'^@(freezed|Freezed\(toJson: false\))$', multiLine: true),
              code),
          classes);
      expect(code, isNot(contains('FreezedMapOptions')));
    });

    test('are part of the cache key', () {
      String key(bool freezedPatterns) => GeneratorCache.computeKey(
            inputPath: 'lib/a.graphql',
            content: 'query A { a }',
            freezedPatterns: freezedPatterns,
          );

      expect(key(true), isNot(key(false)));
    });
  });

  group('freezed_patterns option', () {
    bool parse(Map<String, dynamic> options) => MkGraphQLConfig.fromOptions(
          BuilderOptions(options),
          autoDetectedSchemaPath: 'lib/schema.graphql',
        ).freezedPatterns;

    test('defaults to off', () {
      expect(parse({}), isFalse);
    });

    test('accepts both key spellings', () {
      expect(parse({'freezed_patterns': true}), isTrue);
      expect(parse({'freezedPatterns': true}), isTrue);
    });

    test('rejects a value that is not a boolean', () {
      expect(
        () => parse({'freezed_patterns': 'yes'}),
        throwsA(isA<ArgumentError>().having(
          (e) => e.toString(),
          'message',
          contains('freezed_patterns'),
        )),
      );
    });
  });
}
