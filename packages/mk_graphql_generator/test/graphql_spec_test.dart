import 'package:mk_graphql_generator/src/generator/orchestrator/generator_orchestrator.dart';
import 'package:mk_graphql_generator/src/generator/schema/schema_generator.dart';
import 'package:test/test.dart';

const _schemaPath = 'lib/schema.graphql';

/// Every library generated from [schema], as one text with single spaces.
Future<String> _schema(String schema, {Set<String>? operations}) async =>
    _flat(await GeneratorOrchestrator.generateForGraphQLFile(
      content: schema,
      inputPath: _schemaPath,
      schemaPath: _schemaPath,
      schemaOperations: operations,
      schemaModels: true,
      useCache: false,
    ));

Future<String> _operation(String schema, String operation) async =>
    _flat(await GeneratorOrchestrator.generateForGraphQLFile(
      content: operation,
      inputPath: 'lib/ops.graphql',
      schemaPath: _schemaPath,
      schemaContent: schema,
      useCache: false,
    ));

String _flat(GeneratedBundle bundle) =>
    bundle.files.values.join('\n').replaceAll(RegExp(r'\s+'), ' ');

/// The declaration of [name], up to the next one.
String _class(String code, String name) => RegExp(
      '(?:abstract|sealed) class $name\\b.*?'
      r'(?=(?:abstract|sealed) class|extension |$)',
    ).firstMatch(code)![0]!;

void main() {
  group('type system', () {
    test('extensions are merged into what they extend', () async {
      final code = await _schema('''
        type Query { a: A }
        type A { x: Int }
        type B { x: Int }
        interface I { x: Int }
        enum E { ONE }
        input In { x: Int }
        union U = A
        extend type A implements I { y: String! }
        extend enum E { TWO }
        extend input In { y: E }
        extend union U = B
        extend type Query { b: B }
      ''');

      expect(_class(code, 'AModel'), contains('required String y'));
      expect(_class(code, 'AModel'), contains('implements UModel, IModel'));
      expect(_class(code, 'BModel'), contains('implements UModel'));
      expect(code, contains('@JsonValue("TWO") two'));
      expect(_class(code, 'In'), contains('E? y'));
      expect(code, contains('Future<BModel?> b('));
    });

    test('the schema definition names the root types', () async {
      const schema = '''
        schema { query: RootQuery }
        extend schema { mutation: Changes }
        type RootQuery { user: User! }
        type Changes { rename: User! }
        type Subscription { plan: String! }
        type User { id: ID! sub: Subscription root: RootQuery! }
      ''';
      final code = await _schema(schema);

      expect(code, contains('Future<UserModel> user('));
      expect(code, contains('Future<UserModel> rename('));
      expect(code, isNot(contains('RootQueryModel')));
      // An ordinary type here, whatever its name.
      expect(code, contains('class SubscriptionModel'));

      final operation = await _operation(schema,
          r'query Q($a: Boolean!) { ... @include(if: $a) { user { id } } }');
      expect(operation, contains('... on RootQuery @include'));
      expect(operation, contains('required String id'));
    });

    test('defaults make a field optional, sent only if Dart can express them',
        () async {
      final code = await _schema(r'''
        type Query { a: Int }
        scalar DateTime
        enum E { ONE TWO }
        input Nested { a: Int! }
        input In {
          enums: [E!]! = [ONE, TWO]
          single: [Int!] = 5
          floats: [[Float]] = [[1, null]]
          id: ID! = 7
          text: String = "$5"
          none: String = null
          date: DateTime! = "2020-01-01"
          nested: Nested! = { a: 1 }
        }
      ''');
      final input = _class(code, 'In');

      expect(input, contains('@Default(const [E.one, E.two]) List<E> enums'));
      expect(input, contains('@Default(const [5]) List<int> single'));
      expect(
          input,
          contains(
              '@Default(const [ const [1, null], ]) List<List<double?>?>'));
      expect(input, contains("@Default('7') String id"));
      expect(input, contains(r'@Default("\$5") String text'));
      expect(input, contains('(includeIfNull: false) String? none'));
      expect(input, contains('(includeIfNull: false) DateTime? date'));
      expect(input, contains('(includeIfNull: false) Nested? nested'));
    });

    test('@oneOf inputs assert that one field is set', () async {
      final code = await _schema('''
        type Query { a: Int }
        input By @oneOf { id: ID email: String }
      ''');

      expect(
          _class(code, 'By'),
          contains("'(id == null ? 0 : 1) + (email == null ? 0 : 1) == 1', "
              "'Set exactly one field'"));
    });

    test('descriptions and deprecations carry over', () async {
      const schema = '''
        type Query { user: User }
        """A person."""
        type User {
          """
          The name.

          In full.
          """
          name: String @deprecated(reason: "Use \$full")
          old: Int @deprecated
        }
        "How" enum E { "First" ONE @deprecated }
      ''';
      final code = await _schema(schema);
      final operation = await _operation(schema, 'query Q { user { name } }');

      expect(code, contains('/// A person. @Freezed'));
      expect(code, contains('/// How @JsonEnum() enum E { /// First'));
      expect(code, contains('@Deprecated("No longer supported") int? old'));
      for (final text in [code, operation]) {
        expect(
            text,
            contains(r'/// The name. /// /// In full. '
                r'@Deprecated("Use \$full") String? name'));
      }
    });

    test('uploads are left for the link, wherever they are', () async {
      const schema = '''
        scalar Upload
        input In { file: Upload! }
        type Query { a: Int }
        type Mutation { send(files: [Upload!]!, in: In): Int }
      ''';
      final code = await _schema(schema, operations: const {});
      final operation = await _operation(schema,
          r'mutation S($f: [Upload!]!, $i: In) { send(files: $f, in: $i) }');

      const converted = '@JsonKey(fromJson: _upload, toJson: _upload)';
      const converter = 'dynamic _upload(dynamic value) => value;';
      expect(code, contains('$converted required Upload file'));
      expect(code, contains("mk_graphql.dart' show Upload;"));
      expect(converter.allMatches(code), hasLength(1));
      expect(operation, contains('$converted required List<Upload> f'));
      expect(converter.allMatches(operation), hasLength(1));
      // Otherwise the file inside `In` would not be found.
      expect(operation, contains('@JsonSerializable(explicitToJson: true,'));
    });

    test('optional fields can be sent as an explicit null', () async {
      const schema = '''
        type Query { a: Int }
        type Mutation { edit(id: ID!, nick: String, by: By, in: In): Int }
        input In { id: ID! index: Int = 1 class: String }
        input Req { id: ID! }
        input By @oneOf { id: ID }
      ''';
      final code = await _schema(schema);
      final operation = await _operation(schema,
          r'mutation E($id: ID!, $nick: String) { edit(id: $id, nick: $nick) }');

      expect(
          code,
          contains("enum InNullable { "
              "gIndex('index'), gClass('class'); "));
      expect(_class(code, 'In'),
          contains('@Default(const {}) Set<InNullable> explicitNulls'));
      expect(_class(code, 'In'),
          contains('for (final field in explicitNulls) field.graphQLName'));
      // Nothing optional, or null not allowed.
      expect(code, isNot(contains('ReqNullable')));
      expect(code, isNot(contains('ByNullable')));
      // Responses don't have it.
      expect(_class(code, 'EditData'), isNot(contains('explicitNulls')));

      expect(operation, contains("enum EVarsNullable { nick('nick'); "));
      expect(
          operation, contains('Set<EVarsNullable> explicitNulls = const {},'));
      expect(operation, contains('explicitNulls: explicitNulls'));
    });

    test('explicit null names avoid the members of their enum', () async {
      final code = await _schema(
          'type Query { a: Int } input In { graphQLName: Int index: Int }');

      expect(
          code,
          contains("enum InNullable { "
              "gGraphQLName('graphQLName'), gIndex('index');"));
    });

    test('model fields a schema operation cannot select are nullable',
        () async {
      final code = await _schema('''
        type Query { user: User }
        type User { id: ID! posts: [Post!]! top(n: Int!): Tag! tag: Tag! }
        type Post { author: User! tag: Tag! }
        type Tag { id: ID! }
      ''');

      expect(_class(code, 'UserModel'), contains('List<PostModel>? posts'));
      expect(_class(code, 'UserModel'), contains(' TagModel? top'));
      expect(_class(code, 'UserModel'), contains('required TagModel tag'));
      expect(_class(code, 'PostModel'), contains('UserModel? author'));
    });
  });

  group('schema operations', () {
    Future<String> all(String schema, {int depth = 6}) async =>
        _flat(await GeneratorOrchestrator.generateForGraphQLFile(
          content: schema,
          inputPath: _schemaPath,
          schemaPath: _schemaPath,
          maxSelectionDepth: depth,
          useCache: false,
        ));

    test('a field past the selection depth is nullable', () async {
      final code = await all(
        'type Query { a: A! } type A { b: B! } type B { x: Int! c: C! } '
        'type C { x: Int! }',
        depth: 2,
      );

      expect(code, contains('query A { a { b { x } } }'));
      expect(_class(code, 'AModel'), contains('required BModel b'));
      expect(_class(code, 'BModel'), contains('CModel? c'));
    });

    test('a member that is already being selected keeps its fields', () async {
      final code = await all('type Query { me: User } '
          'interface Node { id: ID! } '
          'type User implements Node { id: ID! name: String! hit: Hit '
          'node: Node } '
          'type Post { text: String! } union Hit = User | Post');

      expect(
          code,
          contains('query Me { me { id name '
              'hit { __typename ... on User { id name } ... on Post { text } } '
              'node { __typename id ... on User { id name } } } }'));
    });

    test('fields of different types in a union get aliases', () async {
      final code = await all('type Query { who: Who named: Named } '
          'interface Named { name: String } '
          'type User implements Named { name: String! home: Town same: Int } '
          'type Org implements Named { name: String home: City same: Int } '
          'type Bot { name: String home: Town } '
          'type Town { size: Int } type City { size: Float } '
          'union Who = User | Org | Bot');

      expect(
          code,
          contains('query Who { who { __typename '
              '... on User { name home { size } same } '
              '... on Org { name__Org: name home__Org: home { size } same } '
              '... on Bot { name__Bot: name home { size } } } }'));
      // An implementer may narrow the type of an interface's field.
      expect(
          code,
          contains('query Named { named { __typename name '
              '... on User { name__User: name home { size } same } '
              '... on Org { name home__Org: home { size } same } } }'));
      expect(
          _class(code, 'OrgModel'),
          allOf(
            contains('@JsonKey(readValue: _aliased) String? name'),
            contains('@JsonKey(readValue: _aliased) CityModel? home'),
            contains(' int? same'),
            isNot(contains('_aliased) int')),
          ));
      expect(
          code,
          contains("Object? _aliased(Map<dynamic, dynamic> json, String key) "
              "=> json['\${key}__\${json['__typename']}'] ?? json[key];"));
    });

    test('an operation without a selection has aliases of its own', () async {
      // Unlike those of schema operations, these end up in the cache.
      final code = await _operation(
          'type Query { who: Who } type User { name: String! } '
              'type Org { name: String } union Who = User | Org',
          'query Q { who }');

      expect(code, contains('name_Org: name'));
      expect(code, contains('String? nameOrg'));
    });

    test('comparing the members of a large interface is fast', () async {
      final types = [
        for (var i = 0; i < 300; i++)
          'type T$i implements Node { id: ID! owner: T${(i * 7 + 1) % 300} '
              'parent: T${(i * 3 + 2) % 300} '
              'items: [T${(i + 5) % 300}!]! }',
      ].join(' ');

      // Took 20 s when each pair of types was compared anew.
      await all('type Query { node: Node } interface Node { id: ID! } $types',
          depth: 2);
    }, timeout: const Timeout(Duration(seconds: 10)));

    test('different object types with matching fields need no alias', () async {
      final code = await all('type Query { any: Any } union Any = A | B '
          'type A { to: C } type B { to: D } '
          'type C { x: Int back: C } type D { x: Int y: Int back: D }');

      expect(code, isNot(contains('_aliased')));
      expect(code, contains('... on B { to { x y } }'));
    });

    test('root fields of the same name on two root types', () async {
      final code =
          await all('type Query { log: Int } type Mutation { log: Int }'
              ' type Subscription { log: Int }');

      expect(code, contains('class LogReq '));
      expect(code, contains('Future<int?> log('));
      expect(code, contains('class LogMutationReq '));
      expect(code, contains('mutation LogMutation { log }'));
      expect(code, contains('Future<int?> logMutation('));
      expect(code, contains('Stream<int?> logSubscription('));
    });

    test('a name made up for a clash is not taken either', () async {
      final code = await all('type Query { log: Int logMutation: Int } '
          'type Mutation { log: Int }');

      expect('class LogMutationReq '.allMatches(code), hasLength(1));
      expect(code, contains('mutation LogMutation2 { log }'));
      expect(code, contains('Future<int?> logMutation2('));
    });
  });

  group('operations', () {
    const schema = '''
      type Query { node: Node search: [Hit!]! text(q: String): String car: CarModel }
      interface Node { id: ID! }
      interface Dated implements Node { id: ID! at: String! }
      type A implements Node & Dated { id: ID! at: String! a: Int! }
      type B implements Node & Dated { id: ID! at: String! }
      type C implements Node { id: ID! }
      union Hit = A | C
      type CarModel { id: ID! }
    ''';

    test('a fragment on another interface applies to its implementers',
        () async {
      final code = await _operation(schema,
          'query Q { node { id ... on Dated { at ... on A { a } } } search { ... on Dated { at } ... on Node { id } } }');

      expect(_class(code, 'QNodeAModel'), contains('required String at'));
      expect(_class(code, 'QNodeAModel'), contains('required int a'));
      expect(_class(code, 'QNodeBModel'), contains('required String at'));
      expect(_class(code, 'QNodeBModel'), isNot(contains('int')));
      expect(_class(code, 'QNodeUnknownModel'), isNot(contains(' at')));
      expect(_class(code, 'QSearchAModel'), contains('required String at'));
      expect(_class(code, 'QSearchCModel'), contains('required String id'));
      expect(_class(code, 'QSearchCModel'), isNot(contains(' at')));
    });

    test('a lone fragment on one member does not stand for the others',
        () async {
      final code = await _operation(
          schema, 'query Q { node { ...Bits } } fragment Bits on A { a }');

      expect(_class(code, 'QNodeModel'), contains("'A' => QNodeAModel"));
      expect(_class(code, 'QNodeModel'), contains('_ => QNodeUnknownModel'));
    });

    test('block strings survive in the document', () async {
      final code =
          await _operation(schema, 'query Q { text(q: """one "two" """) }');

      expect(code, contains("_document = r'''query Q"));
    });

    test('an unnamed operation is named in its document too', () async {
      final code = await _operation(schema, '{ car { id } }');

      expect(code, contains('query AnonymousOperation {'));
      expect(code, contains('=> "AnonymousOperation"'));
    });

    test('introspection fields are typed', () async {
      final code = await _operation(
          schema, 'query Q { __schema { types { name kind } } }');

      expect(code, contains('required List<QSchemaTypesModel> types'));
      expect(
          _class(code, 'QSchemaTypesModel'), contains('required String kind'));
    });

    test('names the client already uses are escaped', () async {
      final code = await _operation(schema,
          r'query stream($headers: String, $future: String) { text(q: $headers) b: text(q: $future) }');

      expect(code, contains('Future<StreamModel> gStream({'));
      expect(code, contains('String? gHeaders,'));
      expect(code, contains('headers: gHeaders'));
      expect(code, contains('return this.future('));
    });

    test('a type whose name ends in Model gets its own model', () async {
      final code = await _schema(schema);

      expect(code, contains('class CarModelModel'));
      expect(code, contains('Future<CarModelModel?> car('));
    });
  });

  group('Dart names', () {
    test('clashes with members and with each other are resolved', () {
      expect(
        SchemaGenerator.identifiers(
            ['_id', 'id', 'ID', 'hashCode', 'toJson', '_1080p', 'class']),
        {
          '_id': 'id2',
          'id': 'id',
          'ID': 'id3',
          'hashCode': 'gHashCode',
          'toJson': 'gToJson',
          '_1080p': 'g1080p',
          'class': 'gClass',
        },
      );
    });

    test('enum values avoid the members of a Dart enum', () async {
      final code = await _schema(
          'type Query { a: Int } enum E { index values fooBar FOO_BAR }');

      expect(code, contains('@JsonValue("index") gIndex'));
      expect(code, contains('@JsonValue("values") gValues'));
      expect(code, contains('@JsonValue("fooBar") fooBar'));
      expect(code, contains('@JsonValue("FOO_BAR") fooBar2'));
    });
  });
}
