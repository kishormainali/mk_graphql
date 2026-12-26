# Offline-first, Part 1: Cache Fixes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Cached queries stay readable when their data loops back on itself, and `client.dispose()` no longer erases a saved cache. Released as `mk_graphql` 1.8.1.

**Architecture:** `InMemoryCache` expands whole records today, which never ends for entities that refer to each other. A new `Selection` class describes what a request's document selects, and reads expand only that. The stored records don't change. Separately, the client remembers whether it created its cache and clears only that one on dispose.

**Tech Stack:** Dart, `gql` AST, `flutter_test`, `hive_ce`.

**Spec:** `docs/superpowers/specs/2026-12-26-offline-first-design.md`, "Part 1 — cache fixes". Parts 2 and 3 (the queue and SQLite) get their own plans once this has landed.

## Global Constraints

- Core keeps `flutter: '>=3.47.0'` and `sdk: '>=3.11.0 <4.0.0'`. No new dependency.
- "The storage format does not change": records, request keys and Hive boxes written by 1.8.0 must read as before.
- `readFragment` "keeps today's behaviour".
- Work on a branch from `main`, `fix/cache-looping-data`. Never push, tag or publish without the user asking.
- `dart format` and `flutter analyze` are clean before each commit.
- Run package commands from `packages/mk_graphql` unless a step says otherwise.

## Review Focus

1. **Two fragments select different fields of the same object:** both sets of fields are returned. (Task 1, `combine sub-selections`)
2. **A hand-written request whose data doesn't match its document:** it still reads, as in 1.8.0. (Task 1, `falls back to a full read`)
3. **Looping data loaded from a Hive box:** nested maps come back as `Map<dynamic, dynamic>` and must still be followed. (Task 1, `after a Hive reopen`)
4. **An inner object lacking a field the query needs,** because another query cached less of it: a miss, never a crash or a half-filled result. (Task 1, `missing required field`)
5. **Two clients sharing one cache:** disposing one leaves the other's data. (Task 2, `shared cache`)

## File Structure

| File | Responsibility |
|---|---|
| Create `packages/mk_graphql/lib/src/cache/selection.dart` | What a document selects on an object. Knows nothing about records or the cache. Not exported. |
| Modify `packages/mk_graphql/lib/src/cache/in_memory_cache.dart` | Reads records by `Selection`. |
| Modify `packages/mk_graphql/lib/src/client/client.dart` | Cache ownership on dispose. |
| Create `packages/mk_graphql/test/selection_read_test.dart` | Tests for Task 1. |
| Modify `packages/mk_graphql/test/hive_cache_test.dart` | Tests for Task 2. |
| Modify `packages/mk_graphql/benchmark/cache_benchmark_test.dart` | A read that isn't memoized. |
| Modify `generator_e2e/` and `.github/workflows/ci-mk_graphql_generator.yml` | Proof with generated code. |

---

### Task 1: Read only what the query selects

**Files:**
- Create: `lib/src/cache/selection.dart`
- Modify: `lib/src/cache/in_memory_cache.dart` (`_readEntry`, near line 95; `_denormalize`, near line 536)
- Modify: `benchmark/cache_benchmark_test.dart`
- Test: `test/selection_read_test.dart`

**Interfaces:**
- Consumes: `GraphQLRequest.documentNode`, `GraphQLRequest.operationName`, `RecordSource.isRef`, `RecordSource.getRefId`.
- Produces, in `selection.dart`:

```dart
/// What a document selects on one object. Built on demand, one level at a time.
class Selection {
  /// The root selection of [request]'s operation. Null if its document can't be
  /// parsed or has no operation of that name (a [CompositeGraphQLRequest]).
  static Selection? of(GraphQLRequest request);

  /// The selected fields by response key. Fields that several fragments select
  /// are combined into one.
  Map<String, SelectedField> get fields;
}

class SelectedField {
  String get name;          // `title` in `heading: title`
  Selection? get selection; // null for a field without sub-fields
}
```

- [ ] **Step 1: Measure reads before changing anything**

Add a benchmark, `InMemoryCache.readQuery after a write (500 items)`: each iteration writes a second, unrelated query and then reads the 500-item one, so the read is never memoized. Give the 500-item request a document that matches its data: `query GetPage { items { id name description } }`.

Run: `flutter test benchmark/cache_benchmark_test.dart`
Expected: passes. Write the new `us/op` figure down for step 6.

- [ ] **Step 2: Write the failing tests in `test/selection_read_test.dart`**

Use a request class `_Q(String document, {String operationName = 'Q', _Json Function(_Json)? parse})` whose data is the raw map, modelled on `_Req` in `cache_correctness_test.dart`, and its `_user(id, fields)` helper. `_post(id, fields)` is the same with `__typename: 'Post'`.

```dart
final loop = {
  'user': _user('1', {
    'name': 'Ada',
    'posts': [
      _post('9', {'title': 'Hi', 'author': _user('1', {'name': 'Ada'})}),
    ],
  }),
};
const loopQuery =
    'query Q { user { id name posts { id title author { id name } } } }';

test('looping data is served', () {
  final cache = InMemoryCache()..writeQuery(_Q(loopQuery), loop);
  expect(cache.readQuery(_Q(loopQuery)), loop);
});

test('looping data does not block other queries', () {
  final other = _Q('query Other { user { id name } }', operationName: 'Other');
  final cache = InMemoryCache()
    ..writeQuery(other, {'user': _user('1', {'name': 'Ada'})})
    ..writeQuery(_Q(loopQuery), loop);
  expect(cache.readQuery(other), {'user': _user('1', {'name': 'Ada'})});
});

test('looping data is served after a Hive reopen', ...);
// `reopenWith` as in cache_correctness_test.dart, with loopQuery:
// expect(cache.readQuery(_Q(loopQuery)), loop);

test('several fragments on one object combine sub-selections', () {
  final q = _Q(
    'query Q { user { ...A ... on User { friend { name } } } } '
    'fragment A on User { id friend { id } }',
  );
  final data = {
    'user': _user('1', {'friend': _user('2', {'name': 'Bo'})}),
  };
  final cache = InMemoryCache()..writeQuery(q, data);
  expect(cache.readQuery(q), data);
});

test('aliases select by response key', () {
  final q = _Q('query Q { a: user(id: 1) { id } b: user(id: 2) { id } }');
  final data = {'a': _user('1', {}), 'b': _user('2', {})};
  final cache = InMemoryCache()..writeQuery(q, data);
  expect(cache.readQuery(q), data);
});

test('an alias made by the generator finds the plain name', () {
  // Models of schema operations write `name__Org` back as `name`.
  final q = _Q('query Q { owner { id name__Org: name } }');
  final data = {'owner': {'__typename': 'Org', 'id': '1', 'name': 'Acme'}};
  final cache = InMemoryCache()..writeQuery(q, data);
  expect(cache.readQuery(q), data);
});

test('the operation is chosen by name', () {
  final q = _Q(
    'query Other { user { id } } query Q { user { id name } }',
  );
  final data = {'user': _user('1', {'name': 'Ada'})};
  final cache = InMemoryCache()..writeQuery(q, data);
  expect(cache.readQuery(q), data);
});

test('a field without sub-fields is returned as stored', () {
  final q = _Q('query Q { settings }');
  final data = {'settings': {'theme': {'dark': true}}};
  final cache = InMemoryCache()..writeQuery(q, data);
  expect(cache.readQuery(q), data);
});

test('data that does not match its document falls back to a full read', () {
  final q = _Q('query Q { x }');
  final data = {'user': _user('1', {'name': 'Ada'})};
  final cache = InMemoryCache()..writeQuery(q, data);
  expect(cache.readQuery(q), data);
});

test('a document that cannot be parsed falls back to a full read', () {
  final q = _Q('not graphql');
  final cache = InMemoryCache()..writeQuery(q, {'x': 1});
  expect(cache.readQuery(q), {'x': 1});
});

test('a missing required field is a miss', () {
  // The inner User:2 was cached without a name.
  final small = _Q('query Small { user { friend { id } } }',
      operationName: 'Small');
  final big = _Q('query Q { user { friend { id name } } }',
      parse: (json) => {'n': json['user']['friend']['name'] as String});
  final cache = InMemoryCache()
    ..writeQuery(big, {'user': _user('1', {'friend': _user('2', {})})})
    ..writeQuery(small, {'user': _user('1', {'friend': _user('2', {})})});
  expect(cache.readQuery(big), isNull);
});

test('a watcher ignores records its query does not select', () async {
  final q = _Q('query Q { user { id name } }');
  final cache = InMemoryCache()
    ..writeQuery(q, {'user': _user('1', {'name': 'Ada'})});
  final seen = <Object?>[];
  final sub = cache.watchQuery(q).listen(seen.add);
  cache
    ..writeQuery(_Q(loopQuery), loop)
    ..writeFragment(id: 'Post:9', data: {'title': 'Changed'});
  await pumpEventQueue();
  expect(seen, isEmpty);
  await sub.cancel();
});
```

- [ ] **Step 3: Run them to make sure the right ones fail**

Run: `flutter test test/selection_read_test.dart`
Expected: `looping data is served`, `does not block other queries` and `after a Hive reopen` FAIL with `Actual: <null>`. The others may pass already: they guard behaviour the change could break.

- [ ] **Step 4: Implement `Selection` in `lib/src/cache/selection.dart`**

- `of` keeps its result in an `Expando` keyed by the request's `documentNode`, then by operation name.
- A `Selection` holds the `SelectionSetNode`s that apply to its object and works out `fields` on first use. Building the whole tree up front would be slow for large schema-generated documents.
- Fragment spreads and inline fragments are followed whatever their type condition: the client has no schema. A spread of an unknown fragment is skipped.
- Directives are ignored: a field that `@skip` left out isn't in the record.

- [ ] **Step 5: Read by selection in `in_memory_cache.dart`**

Add `dynamic _readSelected(dynamic value, Selection? selection, Set<String> deps)` and use it in `_readEntry` instead of `_denormalize`.

| `value` | Result |
|---|---|
| any, with `selection` null | `_denormalize(value, deps)`, unchanged, loop guard included |
| a reference | add the ID to `deps`; null if there is no such record, else that record read with the same `selection` |
| a list | each item, with the same `selection` |
| a map | `__typename` if the record has it, then each selected field the record has |
| anything else | `value` |

- A selected field is looked up by its response key. If that key is exactly `{name}__{the record's __typename}`, `name` is looked up as well, and each of the two that the record has is copied under its own key.
- In `_readEntry`, if the root record holds none of the root selection's response keys, read it with `selection` null.
- Replace the `ponytail:` note on `_denormalize` ("circular data is never served from cache") with one line saying who still uses it: `readFragment`, composite requests, and data that doesn't match its document.

- [ ] **Step 6: Run the tests and the benchmark**

Run: `flutter test`
Expected: all pass, `circular entities read as a miss` in `cache_correctness_test.dart` included: its document doesn't match its data, so it covers the fallback.

Run: `flutter test benchmark/cache_benchmark_test.dart`
Expected: the figure from step 1 is no more than 1.25 times higher. If it is, find out why before going on.

- [ ] **Step 7: Commit, with the design and this plan**

```bash
git add lib/src/cache test/selection_read_test.dart benchmark ../../docs/superpowers
git commit -m "fix(cache): serve entities that refer back to each other"
```

---

### Task 2: Disposing the client keeps the saved cache

**Files:**
- Modify: `lib/src/client/client.dart` (factory near line 379, `create` near 447, constructors near 511–540, `dispose` near 1462)
- Test: `test/hive_cache_test.dart`

**Interfaces:**
- Consumes: nothing from Task 1.
- Produces: `final bool _ownsCache;` on `GraphQLClient`, true only when no `cache` was passed.

- [ ] **Step 1: Write the failing tests in `test/hive_cache_test.dart`**

In a new group, `GraphQLClient.dispose`, using the file's own request and data classes:

```dart
test('keeps a cache the app passed in, on disk too', () async {
  final cache = await HiveCache.open(boxName: 'gql_cache_dispose_test');
  final client = GraphQLClient(url: 'https://x.test/graphql', cache: cache);
  cache.writeQuery(req, const _TestData(id: '1', name: 'Alice'));
  await client.dispose();
  await cache.close();

  final reopened = await HiveCache.open(boxName: 'gql_cache_dispose_test');
  expect(reopened.readQuery(req)?.name, 'Alice');
  await reopened.close();
});

test('leaves a shared cache to the other client', () async {
  final cache = InMemoryCache();
  final a = GraphQLClient(url: 'https://x.test/graphql', cache: cache);
  final b = GraphQLClient(url: 'https://x.test/graphql', cache: cache);
  cache.writeQuery(req, const _TestData(id: '1', name: 'Alice'));
  await a.dispose();
  expect(b.cache.readQuery(req)?.name, 'Alice');
  await b.dispose();
});

test('clears a cache the client made itself', () async {
  for (final client in [
    GraphQLClient(url: 'https://x.test/graphql'),
    await GraphQLClient.create(url: 'https://x.test/graphql'),
  ]) {
    client.cache.writeQuery(req, const _TestData(id: '1', name: 'Alice'));
    await client.dispose();
    expect(client.cache.readQuery(req), isNull);
  }
});
```

- [ ] **Step 2: Run them to make sure the first two fail**

Run: `flutter test test/hive_cache_test.dart --plain-name "GraphQLClient.dispose"`
Expected: the first two FAIL with `Actual: <null>`; the third passes.

- [ ] **Step 3: Implement `_ownsCache`**

- Set it from `cache == null` in the default factory and in `fromLink`; `dispose` calls `cache.clear()` only when it is true.
- `create` must not hand the factory a cache of its own making, or that would count as the app's: pass `cache: await cache`, which is null when none was given.
- Say in `dispose()`'s doc comment that a cache passed in is left alone, for the caller to clear or close, as with `Dio`.

- [ ] **Step 4: Run the package's tests**

Run: `flutter test`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add lib/src/client/client.dart test/hive_cache_test.dart
git commit -m "fix(client): keep a cache the app passed in on dispose"
```

---

### Task 3: Prove it with generated code

**Files:**
- Modify: `generator_e2e/lib/graphql/operations.graphql`
- Modify: `generator_e2e/test/generated_code_test.dart`
- Modify: `.github/workflows/ci-mk_graphql_generator.yml`

**Interfaces:**
- Consumes: the behaviour of Task 1. No new names.

- [ ] **Step 1: Add an operation whose data loops**

```graphql
query UserPosts($by: UserBy!) {
  user(by: $by) { id name posts { id title author { id name } } }
}
```

- [ ] **Step 2: Write the test, in the `operations` group**

```dart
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
```

- [ ] **Step 3: Build and run, in `generator_e2e`**

Run: `dart run build_runner build && flutter analyze && flutter test`
Expected: no issues, 11 tests pass. The existing tests `clashing fields of a union, from the network and cache` and `an alias cached by an operation hides no newer value` cover the generator's aliases.

- [ ] **Step 4: Check that the test catches the bug**

Run it with `lib/src/cache/in_memory_cache.dart` from `main` in place, then restore the file.
Expected: the new test FAILS with an `AppServerException`, because `cacheOnly` finds nothing.

- [ ] **Step 5: Run this project when core changes too**

Add `- 'packages/mk_graphql/**'` to both `paths` lists of the workflow. Until now a core change could break generated code without CI noticing.

- [ ] **Step 6: Commit, from the repository root**

```bash
git add generator_e2e .github/workflows/ci-mk_graphql_generator.yml
git commit -m "test(generator): cover looping data, run on core changes"
```

---

### Task 4: Docs and version 1.8.1

**Files:**
- Modify: `docs/mk_graphql/caching.md` (lines 88 and 237–248), `docs/mk_graphql/client-and-requests.md` (line 47), `packages/mk_graphql/llms-full.txt` (line 122 and any mention of circular data), `packages/mk_graphql/CHANGELOG.md`, `packages/mk_graphql/pubspec.yaml`

- [ ] **Step 1: Correct the docs**

- `caching.md`: replace the paragraph "Circular data is not served from cache" with: "**Entities may refer back to each other** (`User:1` → `Post:9` → `User:1`). A read follows the query's own selection, so it ends where the query does. `readFragment` and `CompositeGraphQLRequest` have no single selection to follow, and still miss on such data."
- `caching.md`, persistent cache section: say that `client.dispose()` leaves a cache you passed in alone, so its data is there on the next start, and that `cache.clear()` empties it.
- The `dispose()` rows: "Clears revoke-token listeners and a cache the client created itself, disposes link pipeline."

- [ ] **Step 2: Add the changelog entry and set `version: 1.8.1`**

```markdown
## 1.8.1

- **Fix**: `client.dispose()` emptied a `HiveCache`, on disk too, when followed by `cache.close()` as documented. It now clears only a cache the client created itself; call `cache.clear()` to empty your own.
- **Fix**: queries whose entities refer back to each other (`user { posts { author } }`) are served from the cache. They were always a miss, and so was every other query that reached one of those entities.
- **Behavior change**: a cached read returns only the fields its document selects, and `watchQuery` no longer emits for entities the query doesn't select. This only shows in hand-written requests that read more than they select.
```

- [ ] **Step 3: Run every suite**

Run `flutter test` in `packages/mk_graphql`, `packages/mk_graphql_inspector`, `example` and `generator_e2e`; `dart test` in `packages/mk_graphql_generator`; `dart format --output=none --set-exit-if-changed packages generator_e2e/test`; and `dart pub publish --dry-run` in `packages/mk_graphql`.
Expected: all pass, 0 warnings from the dry run.

- [ ] **Step 4: Commit**

```bash
git add docs packages/mk_graphql
git commit -m "chore: prepare mk_graphql 1.8.1"
```

Then stop: pushing, the pull request and the release are the user's to start.
