# AniList Explorer: the mk_graphql example app

A Flutter app that browses anime on the public [AniList GraphQL API](https://graphql.anilist.co).
It needs no account or server of your own.

| Search and filter | Linked data | Offline |
|---|---|---|
| <img src="screenshots/list.jpg" width="240" alt="The anime list, filtered by genre"> | <img src="screenshots/links.jpg" width="240" alt="Related anime, characters and recommendations"> | <img src="screenshots/offline.jpg" width="240" alt="A saved page, opened without a connection"> |

## Run it

You need Flutter 3.50 or newer.

```bash
cd example
flutter pub get
dart run build_runner build
flutter run
```

## Where to find what

| Feature | File |
|---|---|
| Creating the client: saved cache, retries, inspector, logging | [`lib/di/network_module.dart`](lib/di/network_module.dart) |
| The queries, with one fragment for both related anime and recommendations | [`lib/graphql/anime.graphql`](lib/graphql/anime.graphql) |
| Endless scrolling, search, filters and sorting with `GraphQLPaginator` | [`lib/features/anime/bloc/anime_list_bloc.dart`](lib/features/anime/bloc/anime_list_bloc.dart) |
| Showing the saved copy first, then the server's answer | [`lib/features/anime/bloc/anime_details_cubit.dart`](lib/features/anime/bloc/anime_details_cubit.dart) |
| Data that links back to itself (an anime, its sequel, that one's prequel) | [`lib/features/anime/anime_links.dart`](lib/features/anime/anime_links.dart) |
| Turning client errors into messages for people | [`lib/features/shared/load_problem.dart`](lib/features/shared/load_problem.dart) |
| Request sharing, refreshing, polling, invalidation, retries, pausing in the background | [`lib/features/how_it_works/how_it_works_page.dart`](lib/features/how_it_works/how_it_works_page.dart), the ⚡ button in the app |
| Pausing and resuming with the app | [`lib/main.dart`](lib/main.dart) |
| The traffic inspector, switched on under "How it works" | [`lib/di/inspector_module.dart`](lib/di/inspector_module.dart) |
| Testing without a network, offline included | [`test/saved_copy_test.dart`](test/saved_copy_test.dart) |

State is managed with `flutter_bloc`, navigation with `auto_route`, and dependencies with
`injectable` and `get_it`. `mk_graphql` needs none of them.

## Try it offline

Open a few anime, turn off the network and open them again: each shows its saved copy and says so,
also after restarting the app. Covers may be missing, because the GraphQL cache saves their
addresses, not the images.

## What it doesn't show

AniList only accepts changes from signed-in users, so these are covered by the docs instead:

- Changing data: [getting started](../docs/mk_graphql/getting-started.md#step-3-run-queries--mutations)
- Changes that show before the server answers: [optimistic responses](../docs/mk_graphql/caching.md#optimistic-responses)
- Live updates: [subscriptions](../docs/mk_graphql/getting-started.md#step-7-stream-subscriptions)
- Login and token refresh: [authentication](../docs/mk_graphql/authentication.md)
- File uploads: [multipart uploads](../packages/mk_graphql/README.md#7-multipart-file-uploads)

Changes made offline aren't kept either: a mutation without a connection fails.

## Update the schema

`lib/graphql/schema.graphql` is a small part of AniList's schema, with only what the app uses. To
get all of it, which replaces that file:

```bash
dart run mk_graphql_generator:introspect \
  --url https://graphql.anilist.co \
  --header "Referer: https://anilist.co/graphiql"
```

## Tests

```bash
flutter test
```
