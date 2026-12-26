import 'dart:io';

import 'package:dio/dio.dart';
import 'package:example/di/injection.dart';
import 'package:example/features/anime/anime_links.dart';
import 'package:example/features/anime/anime_list_page.dart';
import 'package:example/features/anime/bloc/anime_details_cubit.dart';
import 'package:example/features/anime/bloc/anime_list_bloc.dart';
import 'package:example/graphql/generated/anime.gql.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mk_graphql/mk_graphql.dart';

/// Stands in for AniList: answers from [_media], or fails when [online] is off.
class _AniList extends Interceptor {
  bool online = true;

  /// Page requests, as sent.
  final pages = <Map<String, dynamic>>[];
  var details = 0;

  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    final body = options.data as Map<String, dynamic>;
    final query = body['query'] as String;
    final variables = body['variables'] as Map<String, dynamic>? ?? {};
    // Longer for this search, so that its reply arrives after a newer one.
    if (variables['search'] == 'slow') {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (!online) {
      return handler.reject(
        DioException.connectionError(requestOptions: options, reason: 'off'),
        true,
      );
    }
    final Map<String, dynamic> data;
    if (query.contains('query GetGenres')) {
      data = {
        'GenreCollection': ['Action', 'Ecchi', 'Hentai', 'Drama'],
      };
    } else if (query.contains('query GetAnimeDetails')) {
      details++;
      data = {'Media': _details(variables['id'] as int)};
    } else {
      pages.add(variables);
      final page = variables['page'] as int;
      final first = variables['search'] == 'slow' ? 900 : page * 100;
      data = {
        'Page': {
          '__typename': 'Page',
          'pageInfo': {
            '__typename': 'PageInfo',
            'currentPage': page,
            'hasNextPage': page < 3,
          },
          'media': [for (var i = 0; i < 20; i++) _media(first + i)],
        },
      };
    }
    handler.resolve(
      Response(requestOptions: options, statusCode: 200, data: {'data': data}),
    );
  }
}

Map<String, dynamic> _media(
  int id, {
  String type = 'ANIME',
  bool isAdult = false,
  List<String> genres = const ['Action'],
}) => {
  '__typename': 'Media',
  'id': id,
  'type': type,
  'isAdult': isAdult,
  'genres': genres,
  'title': {'__typename': 'MediaTitle', 'romaji': 'Anime $id'},
};

/// Anime 1 and 2 are each other's sequel and prequel.
Map<String, dynamic> _details(int id) => {
  ..._media(id),
  'episodes': 25,
  'relations': {
    '__typename': 'MediaConnection',
    'edges': [
      {
        '__typename': 'MediaEdge',
        'relationType': id == 1 ? 'SEQUEL' : 'SIDE_STORY',
        'node': _media(3 - id),
      },
      for (final hidden in [
        _media(50, type: 'MANGA'),
        _media(51, isAdult: true),
        _media(52, genres: ['Ecchi']),
      ])
        {'__typename': 'MediaEdge', 'relationType': 'OTHER', 'node': hidden},
    ],
  },
  'characters': {
    '__typename': 'CharacterConnection',
    'edges': [
      {
        '__typename': 'CharacterEdge',
        'role': 'MAIN',
        'node': {
          '__typename': 'Character',
          'id': 7,
          'name': {'__typename': 'CharacterName', 'full': 'Mikasa'},
        },
      },
    ],
  },
  'recommendations': {
    '__typename': 'RecommendationConnection',
    'nodes': [
      {
        '__typename': 'Recommendation',
        'id': 1,
        'mediaRecommendation': _media(3),
      },
    ],
  },
};

void main() {
  late _AniList server;
  late GraphQLClient client;

  setUp(() {
    server = _AniList();
    client = GraphQLClient(
      url: 'https://anilist.test',
      dio: Dio()..interceptors.add(server),
      defaultFetchPolicy: FetchPolicy.cacheFirst,
    );
  });

  group('list', () {
    late AnimeListBloc bloc;

    setUp(() => bloc = AnimeListBloc(client));
    tearDown(() => bloc.close());

    Future<AnimeListState> settled() async {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      return bloc.state;
    }

    test('leaves out the hidden genres', () async {
      bloc.add(const AnimeListEvent.started());
      expect((await settled()).availableGenres, ['Action', 'Drama']);
    });

    test('refreshing keeps the search, genre and sort', () async {
      bloc
        ..add(const AnimeListEvent.started())
        ..add(const AnimeListEvent.searchChanged('titan'))
        ..add(const AnimeListEvent.genreChanged('Drama'))
        ..add(const AnimeListEvent.sortChanged(MediaSort.scoreDesc));
      await settled();
      server.pages.clear();

      bloc.add(const AnimeListEvent.refreshed());
      final state = await settled();

      expect(state.searchQuery, 'titan');
      expect(state.selectedGenre, 'Drama');
      expect(server.pages.single, {
        'page': 1,
        'perPage': 20,
        'search': 'titan',
        'genre': 'Drama',
        'sort': ['SCORE_DESC'],
      });
    });

    test('shows the last search, also when an older reply is slower', () async {
      bloc.add(const AnimeListEvent.started());
      await settled();
      bloc.add(const AnimeListEvent.searchChanged('slow'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      bloc.add(const AnimeListEvent.searchChanged('fast'));

      expect((await settled()).items.first.id, 100);
    });

    test('a saved list is shown at once, then brought up to date', () async {
      bloc.add(const AnimeListEvent.started());
      await settled();
      server.pages.clear();

      final next = AnimeListBloc(client)..add(const AnimeListEvent.started());
      addTearDown(next.close);
      final first = await next.stream.firstWhere((s) => s.items.isNotEmpty);
      expect(first.items, hasLength(20));
      expect(server.pages, isEmpty);

      await settled();
      expect(server.pages, hasLength(1));
      expect(next.state.errorMessage, isNull);
      expect(next.state.hasMore, isTrue);
    });

    test('offline it keeps the saved list and says why', () async {
      bloc.add(const AnimeListEvent.started());
      await settled();
      server.online = false;

      bloc.add(const AnimeListEvent.refreshed());
      final state = await settled();

      expect(state.items, hasLength(20));
      expect(state.errorMessage, "You're offline.");
    });
  });

  group('details', () {
    late AnimeDetailsCubit cubit;

    setUp(() => cubit = AnimeDetailsCubit(client));
    tearDown(() => cubit.close());

    test('offline without a saved copy it fails', () async {
      server.online = false;
      await cubit.load(1);
      expect(cubit.state, const AnimeDetailsState.failure("You're offline."));
    });

    test('offline it opens anime seen before, also linked ones', () async {
      await cubit.load(1);
      await cubit.load(2);
      server.online = false;

      for (final id in [1, 2]) {
        await cubit.load(id);
        cubit.state.maybeWhen(
          success: (media, problem) {
            expect(media.id, id);
            expect(media.episodes, 25);
            expect(media.relations!.edges!.first!.node!.id, 3 - id);
            expect(problem, "You're offline.");
          },
          orElse: () => fail('${cubit.state}'),
        );
      }
    });

    test(
      'a failed refresh keeps the page, the next one clears the note',
      () async {
        await cubit.load(1);
        final states = <AnimeDetailsState>[];
        final sub = cubit.stream.listen(states.add);
        addTearDown(sub.cancel);

        server.online = false;
        await cubit.refetch(1);
        server.online = true;
        await cubit.refetch(1);
        await Future<void>.delayed(Duration.zero);

        expect(
          [
            for (final s in states)
              s.maybeWhen(success: (_, p) => p, orElse: () => s),
          ],
          ["You're offline.", null],
        );
      },
    );
  });

  test('an anime seen before opens offline after a restart', () async {
    final dir = await Directory.systemTemp.createTemp('example_saved_copy_');
    Hive.init(dir.path);
    addTearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });

    Future<AnimeDetailsState> open() async {
      final cache = await HiveCache.open(boxName: 'saved');
      final client = GraphQLClient(
        url: 'https://anilist.test',
        dio: Dio()..interceptors.add(server),
        cache: cache,
        defaultFetchPolicy: FetchPolicy.cacheFirst,
      );
      final cubit = AnimeDetailsCubit(client);
      await cubit.load(1);
      await cubit.close();
      await client.dispose();
      await cache.close();
      return cubit.state;
    }

    await open();
    server.online = false;
    (await open()).maybeWhen(
      success: (media, problem) {
        expect(media.relations!.edges!.first!.node!.title!.romaji, 'Anime 2');
        expect(problem, "You're offline.");
      },
      orElse: () => fail('nothing was saved'),
    );
  });

  testWidgets('links show only anime anyone may see', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        // Large text: the rows must grow with it instead of overflowing.
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            child: AnimeLinks(
              media: GetAnimeDetailsMediaModel.fromJson(_details(1)),
            ),
          ),
        ),
      ),
    );

    expect(find.text('Anime 2'), findsOneWidget);
    expect(find.text('Sequel'), findsOneWidget);
    expect(find.text('Mikasa'), findsOneWidget);
    expect(find.text('Anime 3'), findsOneWidget);
    for (final hidden in [50, 51, 52]) {
      expect(find.text('Anime $hidden'), findsNothing);
    }
  });

  testWidgets('a wide window gets more columns and enough pages', (
    tester,
  ) async {
    getIt.registerFactory(() => AnimeListBloc(client));
    addTearDown(getIt.reset);
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;

    Future<int> columns(Size size) async {
      tester.view.physicalSize = size;
      await tester.pumpWidget(
        MaterialApp(home: AnimeListPage(key: ValueKey(size))),
      );
      // Dio needs real time between frames.
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 20));
      }
      final grid = tester.widget<GridView>(find.byType(GridView));
      final cards = find.descendant(
        of: find.byWidget(grid),
        matching: find.byType(InkWell),
      );
      final top = tester.getTopLeft(cards.first).dy;
      return tester
          .widgetList(cards)
          .where((w) => tester.getTopLeft(find.byWidget(w)).dy == top)
          .length;
    }

    expect(await columns(const Size(375, 812)), 2);
    expect(server.pages.map((p) => p['page']), isNot(contains(2)));
    expect(await columns(const Size(2560, 1440)), 11);
    expect(server.pages.map((p) => p['page']), contains(2));
  });
}
