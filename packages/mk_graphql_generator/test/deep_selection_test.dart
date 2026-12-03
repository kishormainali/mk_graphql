import 'package:build/build.dart';
import 'package:mk_graphql_generator/src/cache/generator_cache.dart';
import 'package:mk_graphql_generator/src/config/builder_options.dart';
import 'package:mk_graphql_generator/src/generator/orchestrator/generator_orchestrator.dart';
import 'package:test/test.dart';

const _schemaPath = 'lib/schema.graphql';

// Nine object levels: past the default cap of six. `Query.u` reaches the
// same chain through a union, which must not cost a level of its own.
const _schema = '''
  type Query { a: A u: U }
  union U = A | Z
  type Z { id: ID }
  type A { b: B }
  type B { c: C }
  type C { d: D }
  type D { e: E }
  type E { f: F }
  type F { g: G }
  type G { h: H }
  type H { leaf: String }
''';

const _chain = 'b { c { d { e { f { g { h { leaf } } } } } } }';

Future<String> _generate(
  String path,
  String content,
  String output, {
  int maxSelectionDepth = MkGraphQLConfig.defaultMaxSelectionDepth,
}) async =>
    (await GeneratorOrchestrator.generateForGraphQLFile(
      content: content,
      inputPath: path,
      schemaPath: _schemaPath,
      schemaContent: path == _schemaPath ? null : _schema,
      maxSelectionDepth: maxSelectionDepth,
      useCache: false,
    ))
        .files[output]!
        .replaceAll(RegExp(r'\s+'), ' ');

Future<String> _schemaLibrary({int maxSelectionDepth = 6}) =>
    _generate(_schemaPath, _schema, 'generated/schema.gql.dart',
        maxSelectionDepth: maxSelectionDepth);

void main() {
  test('schema requests stop at max_selection_depth by default', () async {
    final code = await _schemaLibrary();
    expect(code, contains('a { b { c { d { e { f { __typename } } } } } }'));
  });

  test('schema requests select to a raised max_selection_depth', () async {
    final code = await _schemaLibrary(maxSelectionDepth: 10);
    expect(code, contains('a { $_chain }'));
  });

  test('a union member does not count as a level', () async {
    final code = await _schemaLibrary(maxSelectionDepth: 8);
    expect(code, contains('u { __typename ... on A { $_chain }'));
  });

  test('an operation field without a selection uses max_selection_depth',
      () async {
    final code = await _generate(
        'lib/ops.graphql', 'query Q { a }', 'generated/ops.gql.dart',
        maxSelectionDepth: 10);
    expect(code, contains('a { $_chain }'));
  });

  test('a hand-written deep selection is kept as written', () async {
    final code = await _generate('lib/ops.graphql', 'query Q { a { $_chain } }',
        'generated/ops.gql.dart');
    expect(code, contains('a { $_chain }'));
  });

  test('max_selection_depth is part of the cache key', () {
    String key(int depth) => GeneratorCache.computeKey(
        inputPath: 'lib/a.graphql',
        content: 'query A { a }',
        maxSelectionDepth: depth);
    expect(key(6), isNot(key(10)));
  });

  group('max_selection_depth option', () {
    int parse(Map<String, dynamic> options) => MkGraphQLConfig.fromOptions(
          BuilderOptions(options),
          autoDetectedSchemaPath: _schemaPath,
        ).maxSelectionDepth;

    test('defaults to 6', () => expect(parse({}), 6));
    test('takes a positive integer', () {
      expect(parse({'max_selection_depth': 12}), 12);
      expect(parse({'maxSelectionDepth': 8}), 8);
    });
    test('rejects anything else', () {
      expect(() => parse({'max_selection_depth': 0}), throwsArgumentError);
      expect(() => parse({'max_selection_depth': '9'}), throwsArgumentError);
    });
  });
}
