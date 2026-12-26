import 'package:gql/language.dart';
import 'package:mk_graphql_generator/src/validation/operation_validator.dart';
import 'package:test/test.dart';

const _schema = r'''
scalar DateTime
enum Role { ADMIN USER }
input UserFilter { role: Role name: String }
interface Node { id: ID! }
type User implements Node {
  id: ID!
  name: String
  role: Role
  friends(first: Int = 10): [User!]!
  joined: DateTime
}
type Post implements Node { id: ID! title: String }
union SearchResult = User | Post
type Query {
  user(id: ID!): User
  users(filter: UserFilter): [User!]!
  search(text: String!): [SearchResult!]!
  node(id: ID!): Node
}
type Mutation { rename(id: ID!, name: String!): User }
''';

List<ValidationIssue> _validate(
  String ops, {
  String schema = _schema,
  Set<String> customScalars = const {},
}) =>
    validateOperations(
      document: parseString(ops),
      schema: parseString(schema),
      customScalars: customScalars,
    );

void main() {
  group('valid documents', () {
    test('a well-formed query has no issues', () {
      expect(
        _validate(
            r'query Q($id: ID!) { user(id: $id) { id name friends { id } } }'),
        isEmpty,
      );
    });

    test('fragments on introspection types are allowed', () {
      expect(
          _validate('query Q { __type(name: "User") { ...T } } '
              'fragment T on __Type { name fields { name } }'),
          isEmpty);
    });

    test('__typename, __schema and __type are always allowed', () {
      expect(_validate('query Q { __typename __schema { types { name } } }'),
          isEmpty);
      expect(_validate(r'query Q { user(id: "1") { __typename } }'), isEmpty);
    });

    test('an object field with no selection set is allowed', () {
      // The generator synthesizes the selection set for these.
      expect(_validate(r'query Q($id: ID!) { user(id: $id) }'), isEmpty);
    });

    test('variables of enum, input, built-in and custom scalar types', () {
      expect(
        _validate(
          r'query Q($f: UserFilter, $r: Role, $d: DateTime, $n: [Int!]) '
          r'{ users(filter: $f) { id } }',
        ),
        isEmpty,
      );
    });

    test('a scalar declared only in build.yaml is accepted', () {
      expect(
        _validate(r'query Q($d: FuzzyDate) { __typename }',
            customScalars: {'FuzzyDate'}),
        isEmpty,
      );
    });

    test('inline fragments on union members and interface implementers', () {
      expect(
        _validate(r'''
query Q {
  search(text: "a") { __typename ... on User { name } ... on Post { title } }
  node(id: "1") { id ... on User { name } }
}'''),
        isEmpty,
      );
    });

    test('named fragments defined in the same document', () {
      expect(
        _validate(r'''
fragment U on User { id name }
query Q($id: ID!) { user(id: $id) { ...U } }'''),
        isEmpty,
      );
    });

    test('fields added by a type extension count', () {
      expect(
        _validate(
          'query Q { extra }',
          schema: '$_schema\nextend type Query { extra: Int }',
        ),
        isEmpty,
      );
    });

    test('custom root operation type names from a schema definition', () {
      expect(
        _validate(
          'query Q { hello }',
          schema: 'schema { query: Root }\ntype Root { hello: String }',
        ),
        isEmpty,
      );
    });

    test('types declared in the operations document itself count', () {
      expect(
        _validate(r'''
enum Local { A }
query Q($l: Local) { __typename }'''),
        isEmpty,
      );
    });
  });

  group('field errors', () {
    test('an unknown field names the field and parent type and suggests', () {
      final issues =
          _validate(r'query Q($id: ID!) { user(id: $id) { id nmae } }');

      expect(issues, hasLength(1));
      expect(issues.single.message, contains('nmae'));
      expect(issues.single.message, contains('User'));
      expect(issues.single.message, contains('name'));
    });

    test('an unknown field deep in a selection is found', () {
      expect(
        _validate(
            r'query Q($id: ID!) { user(id: $id) { friends { friends { nope } } } }'),
        hasLength(1),
      );
    });

    test('an unknown root field', () {
      final issues = _validate('query Q { nothing { id } }');
      expect(issues.single.message, contains('nothing'));
      expect(issues.single.message, contains('Query'));
    });

    test('a selection on a union other than __typename is an error', () {
      final issues = _validate('query Q { search(text: "a") { id } }');
      expect(issues.single.message, contains('SearchResult'));
    });

    test('a mutation when the schema has none', () {
      final issues = _validate(
        'mutation M { x }',
        schema: 'type Query { a: Int }',
      );
      expect(issues.single.message, contains('mutation'));
    });
  });

  group('argument errors', () {
    test('an unknown argument', () {
      final issues = _validate(r'query Q { user(id: "1", bogus: 1) { id } }');
      expect(issues.single.message, contains('bogus'));
    });

    test('a missing required argument', () {
      final issues = _validate('query Q { user { id } }');
      expect(issues.single.message, contains('id'));
    });

    test('an omitted optional or defaulted argument is fine', () {
      expect(_validate(r'query Q { users { friends { id } } }'), isEmpty);
    });
  });

  group('type errors', () {
    test('an unknown variable type', () {
      final issues = _validate(r'query Q($id: Nope!) { __typename }');
      expect(issues.single.message, contains('Nope'));
    });

    test('a fragment on an unknown type', () {
      final issues = _validate(r'''
fragment F on Ghost { id }
query Q { __typename }''');
      expect(issues.single.message, contains('Ghost'));
    });

    test('an inline fragment on an unknown type', () {
      final issues = _validate(
        r'query Q($id: ID!) { user(id: $id) { ... on Ghost { id } } }',
      );
      expect(issues.single.message, contains('Ghost'));
    });

    test('a spread of an undefined fragment', () {
      final issues = _validate(
        r'query Q($id: ID!) { user(id: $id) { ...Missing } }',
      );
      expect(issues.single.message, contains('Missing'));
    });
  });

  test('issues carry the 1-based line of the offending node', () {
    final issues = _validate('query Q {\n  user(id: "1") {\n    nmae\n  }\n}');
    expect(issues.single.line, 3);
  });

  test('every problem is reported, not just the first', () {
    final issues = _validate(
      r'query Q($a: Nope) { user(id: "1", bogus: 1) { nmae } }',
    );
    expect(issues, hasLength(3));
  });
}
