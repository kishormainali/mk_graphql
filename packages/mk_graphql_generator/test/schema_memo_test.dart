import 'package:mk_graphql_generator/src/cache/generator_cache.dart';
import 'package:mk_graphql_generator/src/generator/orchestrator/generator_orchestrator.dart';
import 'package:mk_graphql_generator/src/parser/schema_memo.dart';
import 'package:test/test.dart';

const _schema = '''
type User { id: ID! name: String }
type Query { user(id: ID!): User }
''';

// Built at runtime so each use is a distinct String instance, as the builder's
// per-file `readAsString` calls produce.
String _copy(String s) => String.fromCharCodes(s.codeUnits);

void main() {
  setUp(SchemaMemo.reset);

  group('SchemaMemo.parse', () {
    test('returns the same parsed document for equal content', () {
      final a = SchemaMemo.parse(_copy(_schema));
      final b = SchemaMemo.parse(_copy(_schema));

      expect(identical(a, b), isTrue);
      expect(SchemaMemo.parseCount, 1);
    });

    test('re-parses when the schema content changes', () {
      final a = SchemaMemo.parse(_schema);
      final b = SchemaMemo.parse('$_schema\ntype Extra { id: ID! }');

      expect(identical(a, b), isFalse);
      expect(b.objectTypes.map((t) => t.name.value), contains('Extra'));
      expect(SchemaMemo.parseCount, 2);
    });

    test('does not memoize a schema that fails to parse', () {
      expect(() => SchemaMemo.parse('type {'), throwsA(anything));
      expect(() => SchemaMemo.parse('type {'), throwsA(anything));
      expect(SchemaMemo.parseCount, 2);
    });
  });

  group('SchemaMemo.digest', () {
    test('is equal for equal content and differs for same-length edits', () {
      expect(
        SchemaMemo.digest(_copy(_schema)),
        SchemaMemo.digest(_copy(_schema)),
      );
      expect(
        SchemaMemo.digest(_schema),
        isNot(SchemaMemo.digest(_schema.replaceFirst('name', 'nome'))),
      );
    });
  });

  group('generation', () {
    test('parses a shared schema once across many feature files', () async {
      for (var i = 0; i < 5; i++) {
        await GeneratorOrchestrator.generateForGraphQLFile(
          content: 'query Get$i(\$id: ID!) { user(id: \$id) { id name } }',
          inputPath: 'lib/feature_$i.graphql',
          schemaPath: 'lib/schema.graphql',
          schemaContent: _copy(_schema),
          useCache: false,
        );
      }

      expect(SchemaMemo.parseCount, 1);
    });

    test('cache key changes when only the schema changes', () {
      String key(String schema) => GeneratorCache.computeKey(
            inputPath: 'lib/a.graphql',
            content: 'query A { user { id } }',
            schemaContent: schema,
          );

      expect(key(_schema), key(_copy(_schema)));
      expect(key(_schema), isNot(key(_schema.replaceFirst('name', 'nome'))));
    });
  });
}
