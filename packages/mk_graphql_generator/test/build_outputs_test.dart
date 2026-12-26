import 'package:build/build.dart';
import 'package:mk_graphql_generator/builder.dart';
import 'package:mk_graphql_generator/src/generator/orchestrator/generator_orchestrator.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const _schema = '''
  enum Role { ADMIN }
  input Filter { role: Role }
  type User { id: ID! role: Role }
  type Query { user(filter: Filter): User }
''';

const _operations = r'''
  query GetUser($filter: Filter) { user(filter: $filter) { ...Bits } }
  query OtherUser { user { id } }
  fragment Bits on User { id role }
''';

MkGraphQLBuilder _builder([Map<String, dynamic> options = const {}]) =>
    MkGraphQLBuilder(BuilderOptions(options));

Set<String> _declared(MkGraphQLBuilder builder, String input) => {
      for (final id in expectedOutputs(builder, AssetId('app', input))) id.path,
    };

/// The package paths a build of [input] writes.
Future<Set<String>> _written(
  MkGraphQLBuilder builder,
  String input,
  String content,
) async {
  final schemaPath = builder.config.schemaPath;
  final bundle = await GeneratorOrchestrator.generateForGraphQLFile(
    content: content,
    inputPath: input,
    schemaPath: schemaPath,
    sharedDir: builder.config.sharedDir,
    schemaOperations: builder.config.schemaOperations,
    schemaModels: builder.config.schemaModels,
    schemaContent: input == schemaPath ? null : _schema,
    useCache: false,
  );
  return {
    for (final key in bundle.files.keys)
      p.posix.normalize(p.posix.join(p.posix.dirname(input), key)),
  };
}

void main() {
  const configured = {'schema_path': 'lib/graphql/schema.graphql'};

  group('declared outputs', () {
    test('a feature file produces one library beside it', () {
      final builder = _builder(configured);

      expect(_declared(builder, 'lib/a/b/user.graphql'),
          {'lib/a/b/generated/user.gql.dart'});
      expect(
          _declared(builder, 'lib/user.gql'), {'lib/generated/user.gql.dart'});
    });

    test('do not depend on what the file contains', () async {
      final builder = _builder(configured);
      const input = 'lib/features/user.graphql';

      final one = await _written(builder, input, 'query A { user { id } }');
      final many = await _written(builder, input, _operations);

      expect(one, _declared(builder, input));
      expect(many, one);
    });

    final cases = {
      'the default shared directory': configured,
      'a custom shared directory': {
        ...configured,
        'shared_dir': 'lib/shared/gql',
      },
      'a schema directly in lib': {'schema_path': 'lib/schema.graphql'},
      'a .gql schema': {'schema_path': 'lib/graphql/schema.gql'},
      'no schema operations': {...configured, 'schema_operations': 'none'},
      'all schema operations': {...configured, 'schema_operations': 'all'},
      'one schema operation': {
        ...configured,
        'schema_operations': ['user'],
      },
    };
    cases.forEach((name, options) {
      test('cover everything written, with $name', () async {
        final builder = _builder(options);
        final schema = options['schema_path']! as String;

        for (final (input, content) in [
          (schema, _schema),
          if (!options.containsKey('schema_operations'))
            (schema, 'type Query { a: Int }'),
          ('lib/features/user.graphql', _operations),
          ('lib/user.graphql', 'fragment Only on User { id }'),
        ]) {
          expect(
            _declared(builder, input),
            containsAll(await _written(builder, input, content)),
            reason: '$input: $content',
          );
        }
      });

      test('never name one file twice, with $name', () {
        final builder = _builder(options);
        final inputs = [
          options['schema_path']! as String,
          'lib/graphql/user.graphql',
          'lib/graphql/post.graphql',
          'lib/user.graphql',
        ];

        // build_runner fails the whole build on any repeat.
        final all = [
          for (final input in inputs)
            ...expectedOutputs(builder, AssetId('app', input)),
        ];

        expect(all.toSet(), hasLength(all.length), reason: '$all');
      });
    });

    test('a schema the builder did not know of cannot use shared_dir', () {
      // With neither a configured nor a detected schema, the shared directory
      // can't be declared as an output, so building it must be refused.
      final builder = _builder({'shared_dir': 'lib/shared/gql'});
      expect(builder.config.schemaPath, isNull);

      expect(
        builder.skipReason('lib/graphql/schema.graphql'),
        contains('schema_path'),
      );
      expect(builder.skipReason('lib/graphql/user.graphql'), isNull);
      expect(
          _builder(configured).skipReason(configured['schema_path']!), isNull);
      expect(_builder().skipReason('lib/graphql/schema.graphql'), isNull);
    });

    test('cover a schema found by name when none is configured', () async {
      final builder = _builder();
      // The test package has no lib/**/schema.graphql to auto-detect.
      expect(builder.config.schemaPath, isNull);
      const input = 'lib/graphql/schema.graphql';

      final declared = _declared(builder, input);

      expect(declared, containsAll(await _written(builder, input, _schema)));
      expect(declared.toList(), hasLength(declared.length));
    });
  });
}
