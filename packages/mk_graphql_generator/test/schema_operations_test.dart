import 'package:build/build.dart';
import 'package:mk_graphql_generator/src/cache/generator_cache.dart';
import 'package:mk_graphql_generator/src/config/builder_options.dart';
import 'package:mk_graphql_generator/src/generator/orchestrator/generator_orchestrator.dart';
import 'package:test/test.dart';

const _schema = '''
  enum Color { RED }
  input Filter { color: Color }
  type Query {
    user(filter: Filter): User
    search: [SearchResult!]!
    node: Node
    count: Int
    other: Other
  }
  type Mutation { rename(id: ID!): User drop: Dropped }
  type Subscription { ticks: Int! }

  interface Named { name: String }
  union Actor = User | Bot
  type User implements Named { name: String profile: Profile friend: User }
  type Bot implements Named { name: String }
  type Profile { avatar: Image color: Color }
  type Image { url: String }

  union SearchResult = Post | Comment
  type Post { id: ID! author: Author }
  type Author { name: String }
  type Comment { id: ID! }

  interface Node { id: ID! }
  type Team implements Node { id: ID! }
  type Org implements Node { id: ID! owner: Owner }
  type Owner { id: ID! }

  type Other { id: ID! }
  type Dropped { id: ID! }
''';

const _schemaPath = 'lib/schema.graphql';

Future<Map<String, String>> _files(
  Set<String>? schemaOperations, {
  String path = _schemaPath,
  String content = _schema,
}) async =>
    (await GeneratorOrchestrator.generateForGraphQLFile(
      content: content,
      inputPath: path,
      schemaPath: _schemaPath,
      schemaContent: path == _schemaPath ? null : _schema,
      schemaOperations: schemaOperations,
      useCache: false,
    ))
        .files;

const _library = 'generated/schema.gql.dart';
const _models = 'generated/models/models.dart';

/// The classes a generated file declares.
Set<String> _classes(String? code) => {
      for (final match
          in RegExp(r'^(?:abstract |sealed )class (\w+)', multiLine: true)
              .allMatches(code ?? ''))
        match.group(1)!,
    };

/// The client methods a generated library declares.
bool _hasMethod(String code, String name) =>
    RegExp('> $name\\(').hasMatch(code);

Future<String> _featureLibrary(Set<String>? schemaOperations) async =>
    (await _files(
      schemaOperations,
      path: 'lib/ops.graphql',
      content: 'query Mine { user { name } }',
    ))['generated/ops.gql.dart']!;

void main() {
  group('schema_operations: all', () {
    test('is the default and covers every root field and type', () async {
      final files = await _files(null);

      expect(_classes(files[_library]),
          containsAll(['UserReq', 'DropReq', 'TicksReq', 'OtherData']));
      expect(_classes(files[_models]),
          containsAll(['OtherModel', 'DroppedModel', 'ActorModel']));
      expect(await _featureLibrary(null), contains('models/models.dart'));
    });
  });

  group('schema_operations: none', () {
    test('emits no requests, client methods or models', () async {
      final files = await _files(const {});

      expect(files, isNot(contains(_models)));
      expect(_classes(files[_library]), isEmpty);
      expect(files[_library], isNot(contains('extension ')));
      expect(files[_library], isNot(contains('part ')));
      expect(files[_library], isNot(contains('models/models.dart')));
    });

    test('keeps the enums and inputs operations rely on', () async {
      final files = await _files(const {});

      expect(files, contains('generated/enums/enums.dart'));
      expect(_classes(files['generated/inputs/inputs.dart']), {'Filter'});
      expect(files[_library], contains("export 'enums/enums.dart';"));
      expect(files[_library], contains("export 'inputs/inputs.dart';"));
    });

    test('stops operation libraries exporting the models', () async {
      final library = await _featureLibrary(const {});

      expect(library, isNot(contains('models/models.dart')));
      expect(library, contains('class MineReq'));
      expect(library, contains('enums/enums.dart'));
    });
  });

  group('schema_operations: a list of root fields', () {
    test('emits only the listed operations', () async {
      final library = (await _files({'user', 'ticks'}))[_library]!;

      expect(_classes(library), {
        'UserVars',
        'UserData',
        'UserReq',
        'TicksVars',
        'TicksData',
        'TicksReq',
      });
      expect(_hasMethod(library, 'user'), isTrue);
      expect(_hasMethod(library, 'ticks'), isTrue);
      expect(_hasMethod(library, 'count'), isFalse);
      expect(_hasMethod(library, 'rename'), isFalse);
    });

    test('matches mutation fields too', () async {
      final library = (await _files({'rename'}))[_library]!;

      expect(_classes(library), {'RenameVars', 'RenameData', 'RenameReq'});
    });

    test('emits exactly the types those fields reach', () async {
      final models = (await _files({'user'}))[_models];

      expect(_classes(models), {'UserModel', 'ProfileModel', 'ImageModel'});
    });

    test('drops unions and interfaces a kept type only belongs to', () async {
      final models = (await _files({'user'}))[_models]!;

      // `User` is in `Named` and `Actor`, neither reached: implementing them
      // would name classes that are not generated.
      expect(models, isNot(contains('implements')));
    });

    test('keeps every member of a reached union and interface', () async {
      final models = (await _files({'search', 'node'}))[_models]!;

      expect(_classes(models), {
        'SearchResultModel',
        'PostModel',
        'AuthorModel',
        'CommentModel',
        'NodeModel',
        'TeamModel',
        'OrgModel',
        'OwnerModel',
      });
      expect(models, contains('implements NodeModel'));
      expect(models, contains('implements SearchResultModel'));
    });

    test('with only scalar results emits no models', () async {
      final files = await _files({'count', 'ticks'});

      expect(files, isNot(contains(_models)));
      expect(files[_library], isNot(contains('models/models.dart')));
      expect(await _featureLibrary({'count'}),
          isNot(contains('models/models.dart')));
    });

    test('exports the models from operation libraries when there are some',
        () async {
      expect(await _featureLibrary({'user'}), contains('models/models.dart'));
    });

    test('fails the schema build on a name no root field has', () async {
      await expectLater(
        _files({'user', 'usr'}),
        throwsA(isA<FormatException>().having(
          (e) => e.message,
          'message',
          allOf(contains('schema_operations'), contains('usr')),
        )),
      );
    });

    test('reports an unknown name once, not for every operation file',
        () async {
      expect(await _featureLibrary({'usr'}), contains('class MineReq'));
    });
  });

  test('schema_operations is part of the cache key', () {
    String key(Set<String>? schemaOperations) => GeneratorCache.computeKey(
          inputPath: 'lib/a.graphql',
          content: 'query A { a }',
          schemaOperations: schemaOperations,
        );

    expect({
      key(null),
      key(const {}),
      key({'a'}),
      key({'b'})
    }, hasLength(4));
    expect(key({'a', 'b'}), key({'b', 'a'}));
  });

  group('schema_operations option', () {
    Set<String>? parse(Map<String, dynamic> options) =>
        MkGraphQLConfig.fromOptions(
          BuilderOptions(options),
          autoDetectedSchemaPath: _schemaPath,
        ).schemaOperations;

    test('defaults to all', () {
      expect(parse({}), isNull);
    });

    test('accepts all, none and booleans', () {
      expect(parse({'schema_operations': 'all'}), isNull);
      expect(parse({'schema_operations': 'ALL'}), isNull);
      expect(parse({'schema_operations': true}), isNull);
      expect(parse({'schema_operations': 'none'}), isEmpty);
      expect(parse({'schema_operations': false}), isEmpty);
    });

    test('accepts a list of root fields under either key', () {
      expect(
          parse({
            'schema_operations': ['user', 'rename'],
          }),
          {'user', 'rename'});
      expect(
          parse({
            'schemaOperations': ['user'],
          }),
          {'user'});
      expect(parse({'schema_operations': <Object>[]}), isEmpty);
    });

    test('rejects anything else instead of guessing', () {
      for (final bad in <Object>[
        'user',
        3,
        [1],
        [''],
      ]) {
        expect(
          () => parse({'schema_operations': bad}),
          throwsA(isA<ArgumentError>().having(
            (e) => e.toString(),
            'message',
            contains('schema_operations'),
          )),
          reason: '$bad',
        );
      }
    });
  });
}
