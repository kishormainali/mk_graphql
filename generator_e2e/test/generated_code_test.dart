import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart' hide MultipartFile;
import 'package:flutter_test/flutter_test.dart';
import 'package:generator_e2e/graphql/generated/operations.gql.dart';
import 'package:generator_e2e/graphql/generated/schema.gql.dart';
import 'package:mk_graphql/mk_graphql.dart';

/// Answers every request with [data], keeping what was sent.
class _Server implements HttpClientAdapter {
  Map<String, Object?> data = {};
  late Map<String, dynamic> sent;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final body = options.data;
    sent = jsonDecode(body is String ? body : jsonEncode(body));
    return ResponseBody.fromString(
      jsonEncode({'data': data}),
      200,
      headers: {
        'content-type': ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late _Server server;
  late GraphQLClient client;

  setUp(() {
    server = _Server();
    client = GraphQLClient(
      url: 'https://example.com/graphql',
      dio: Dio()..httpClientAdapter = server,
      defaultFetchPolicy: FetchPolicy.networkOnly,
    );
    addTearDown(client.dispose);
  });

  const user = {
    '__typename': 'User',
    'id': '1',
    'name': 'Ada',
    'role': 'STANDARD_USER',
  };

  group('operations', () {
    test('a fragment, an enum, a date and a field left out', () async {
      server.data = {
        'user': {...user, 'joined': '2020-01-02T00:00:00.000Z'},
      };

      final data = await client.findUser(by: const UserBy(id: '1'));

      expect(data.user!.role, Role.standardUser);
      expect(data.user!.joined, DateTime.utc(2020, 1, 2));
      expect(data.user!.posts, isNull);
      expect(server.sent['variables'], {
        'by': {'id': '1'},
        'withPosts': false,
      });
    });

    test('fragments on another interface and on a member', () async {
      server.data = {'node': user};
      final named = await client.findNode(id: '1');
      expect((named.node as FindNodeNodeUserModel).name, 'Ada');

      server.data = {
        'node': {'__typename': 'Post', 'id': '2', 'title': 'Hi'},
      };
      final post = await client.findNode(id: '2');
      expect((post.node as FindNodeNodePostModel).title, 'Hi');
    });

    test('introspection', () async {
      server.data = {
        '__schema': {
          'types': [
            {'kind': 'OBJECT', 'name': 'User'},
          ],
        },
      };
      final data = await client.types();
      expect(data.schema.types.single.name, 'User');
    });

    test('data that loops back is served from the cache', () async {
      server.data = {
        'user': {
          ...user,
          'posts': [
            {'__typename': 'Post', 'id': '9', 'title': 'Hi', 'author': user},
          ],
        },
      };
      const by = UserBy(id: '1');
      final fetched = await client.userPosts(by: by);

      final cached = await client.userPosts(
        by: by,
        fetchPolicy: FetchPolicy.cacheOnly,
      );
      expect(cached, fetched);
      expect(cached.user!.posts.single.author.name, 'Ada');
    });
  });

  group('variables', () {
    test('unset fields are left out, and explicit nulls sent', () async {
      server.data = {
        'rename': {'__typename': 'User', 'id': '1'},
      };

      await client.renameUser(id: '1');
      expect(server.sent['variables'], {'id': '1'});

      await client.renameUser(
        id: '1',
        explicitNulls: {RenameUserVarsNullable.name},
      );
      expect(server.sent['variables'], {'id': '1', 'name': null});
    });

    test('inputs: defaults, uploads and nested nulls', () {
      final file = Upload.fromBytes([1], filename: 'a.txt');
      final json = SaveUserVars(
        input: UserInput(
          id: '1',
          file: file,
          name: const NameInput(explicitNulls: {NameInputNullable.last}),
          explicitNulls: const {UserInputNullable.gGraphQLName},
        ),
      ).toJson();

      expect(json['input'], {
        'id': '1',
        'file': file,
        'roles': ['ADMIN'],
        'name': {'first': r'a$b', 'last': null},
        'graphQLName': null,
      });
    });

    test('@oneOf takes exactly one field', () {
      expect(() => UserBy(id: '1', name: 'Ada'), throwsAssertionError);
    });
  });

  group('schema operations', () {
    // As a server answers: clashing fields under their aliases.
    const owners = [
      {
        '__typename': 'Bot',
        'id': '1',
        'name': 'R2',
        'home': {'__typename': 'Town', 'size': 3},
      },
      {
        '__typename': 'Org',
        'id': '2',
        'name__Org': 'Acme',
        'home__Org': {'__typename': 'City', 'size': 1.5},
      },
    ];

    test('clashing fields of a union, from the network and cache', () async {
      server.data = {'owners': owners};

      for (final policy in [FetchPolicy.networkOnly, FetchPolicy.cacheOnly]) {
        final data = await client.owners(fetchPolicy: policy);
        expect((data[0] as BotModel).home!.size, 3);
        expect((data[1] as OrgModel).name, 'Acme');
        expect((data[1] as OrgModel).home!.size, 1.5);
      }
      expect(server.sent['query'], contains('name__Org: name'));
    });

    test('an alias cached by an operation hides no newer value', () async {
      server.data = {
        'owners': [
          {'__typename': 'Org', 'id': '2', 'name_Org': 'Old', 'home_Org': null},
        ],
      };
      expect((await client.allOwners()).owners, hasLength(1));

      server.data = {'owners': owners};
      await client.owners();
      final cached = await client.owners(fetchPolicy: FetchPolicy.cacheOnly);
      expect((cached[1] as OrgModel).name, 'Acme');
    });

    test('a member inside itself, and fields too deep to select', () async {
      server.data = {
        'node': {
          ...user,
          'posts': <Object>[],
          'related': {...user, 'id': '2', 'posts': <Object>[]},
        },
      };
      final node = await client.node(id: '1') as UserModel;
      expect((node.related as UserModel).id, '2');

      server.data = {
        'levels': {
          'next': {
            'next': {'value': 1},
          },
        },
      };
      final level = (await client.levels()).next.next;
      expect((level.value, level.next), (1, null));
    });

    test('root fields of one name have methods of their own', () async {
      server.data = {
        'messages': ['Hi'],
      };
      expect(await client.messages(), ['Hi']);
      expect(client.messagesSubscription, isA<Function>());
    });
  });
}
