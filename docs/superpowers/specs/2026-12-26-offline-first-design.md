# Offline-first: queued changes and SQLite storage — Design

Status: approved (2026-12-26).

## Intent and why

The maintainer wants apps built on `mk_graphql` to be fully offline-first with
little effort: screens open and edits are accepted without a connection, and
edits reach the server later. The request started as "SQLite instead of Hive".
Tests against 1.8.0 showed that storage is not what stands in the way:

| Offline, after a restart | 1.8.0 |
|---|---|
| `future()` of a cached query (`cacheFirst`) | works |
| `stream()` of the same | emits the data, then a `NetworkException` |
| any cached query that reaches entities which refer back to each other | cache miss |
| a mutation | fails, its optimistic result is rolled back, never re-sent |
| after `client.dispose()` and `cache.close()`, as documented | the Hive box is empty |

The third row is wider than documented: once `user { posts { author } }` is
cached, *every* query that reaches that user misses, not just that one.

## Goals

- Cached data stays readable whatever shape it has, and survives `dispose()`.
- An app can queue a mutation: it shows at once, survives a restart, and is sent
  when the server can be reached.
- The app can show what is waiting and handle what the server rejected.
- SQLite storage that saves data and queue together, all or nothing.
- One option turns it on. Apps that don't use it see no change.

## Non-goals (first version)

- Merging two people's edits to one item. The last change sent wins, unless the
  server rejects it.
- Items whose ID the server assigns. The app creates the ID (a UUID) and sends it.
- File uploads in queued changes.
- Web. Several tabs would share one database and one queue, which needs a lock
  and a hosted `sqlite3.wasm`. Existing web apps keep working as they do now.
- Encryption of the database, combining queued changes, sending in the
  background while the app is closed, and moving data over from a Hive box (the
  cache refills from the server).
- Loading records on demand. As with `HiveCache`, everything is read at startup.

## Anti-goals (failure even if it "works")

- An unsent change disappearing without the app being told.
- One user's data or unsent changes being shown to, or sent as, another user.
- A change in behaviour for apps that don't turn this on, beyond the fixes in
  part 1.

## Approaches considered (user chose A)

- **A. Queue in core, storage as an add-on (chosen).** The in-memory cache stays
  in front; a separate SQLite package stores records and queue. Existing apps are
  unaffected. Cost: everything is still loaded at startup.
- B. SQLite as the cache itself. Less memory and suited to very large data, but a
  rewrite of the cache, and `Cache` reads are synchronous, so slow reads would
  hold up the UI.
- C. A sync engine such as PowerSync. Needs its own server-side service and
  bypasses the GraphQL API.

## Design

### Part 1 — cache fixes (`mk_graphql` 1.8.1)

**Reads follow the query.** `InMemoryCache` expands whole records today, which
never ends for entities that refer to each other, so they are treated as a miss.
Instead, `_readEntry` walks the request's document alongside the records and
expands only what the document selects. A document has a finite depth, so loops
end by themselves. The storage format does not change.

- A field is looked up by its response key: the alias, or else the name.
- Fragments are followed whatever their type condition, because the client has no
  schema: a field that the record lacks is left out, as now. When several
  fragments select one key, their sub-selections are combined.
- `__typename` is always included.
- A field selected without sub-fields (a JSON scalar) is returned as stored. If
  the stored value is a reference, it is expanded in full, with today's guard.
- Generated schema operations select a clashing field as `name__Org: name`, but
  their models write it back as `name`. An alias of the exact form
  `{name}__{the record's __typename}` is therefore looked up as `name`.
- Hand-written requests may return data that doesn't match their document. If the
  root record has none of the document's root fields, the read falls back to full
  expansion with today's guard. So does a `CompositeGraphQLRequest`, which joins
  several documents.
- `readFragment` has no document and keeps today's behaviour.

A side effect to state in the changelog: a watcher now depends only on records its
query selects, so it emits less often.

**`dispose()` keeps the saved cache.** It calls `cache.clear()`, which `HiveCache`
then writes to disk. It will clear only a cache the client created itself, the
rule already used for `Dio`.

Both fixes ship before the rest and don't depend on it.

### Part 2 — the queue (`mk_graphql` 1.9.0)

#### Turning it on

```dart
final client = await GraphQLClient.create(
  url: 'https://api.example.com/graphql',
  offline: OfflineOptions(
    store: SqliteStore.open(path),
    account: userId, // null while signed out
  ),
);
```

`create` builds a `PersistentCache` over the store, loads it, puts back the
optimistic results of waiting changes, and starts sending. Passing `cache` as well
is an `ArgumentError`. With `offline` set:

- `defaultFetchPolicy` is `cacheFirst` unless given (it is `noCache` otherwise).
- Write times are saved, as with `HiveCache(persistTimestamps: true)`.
- `stream()` and `watchQuery` don't report "no answer from the server" after they
  have delivered cached data. Without cached data the error is reported as now.
- `invalidateQueries` marks matching queries as stale instead of evicting them.
  Evicting while offline would delete the only copy.

#### Queueing a change

```dart
final change = await client.enqueue(
  RenameReq(variables: ..., optimisticResponse: ...),
  updates: [QueryUpdate(ListedReq(...), (data) => data.copyWith(...))],
);
await change.done; // optional: the server's typed result, or its rejection
```

- `enqueue` completes once the change is **saved**. If saving fails it throws and
  nothing is shown. It takes mutations only.
- `optimisticResponse` is shown through the existing optimistic layer.
- `updates` covers what an optimistic result can't: adding to or removing from a
  cached list. Each function runs once, at enqueue, because a function can't be
  saved. What it *changed* is saved, not the whole result: for a list of entities,
  the ones it added (at the start or the end) and removed; for any other field,
  the new value. That is applied on top of the current list on every read. So a
  list that was refetched meanwhile keeps its new items, and when one change is
  rejected its item goes away even if later changes touched the same list.
- An update for a query that isn't cached is skipped.
- A list whose order the function changed, or whose items aren't entities, is
  saved whole.
- `change.done` works while the app runs. After a restart use `pendingChanges`.
- `client.future(mutation)` is unchanged: it is sent now or fails, and doesn't
  wait for queued changes. An app that edits an item offline should queue every
  edit to it.
- Rejected with `ArgumentError`: variables that can't be encoded as JSON (uploads),
  and requests with their own `headers`, which may hold secrets and aren't saved.

#### What is saved

One row per change: a sequence number, a random 128-bit ID, operation name,
document text, variables, optimistic data and query updates as JSON, creation time,
number of attempts, and state (`waiting` or `rejected`, with the error's message
and type).

A change is sent from this row, not from the original request object, so that it
is sent the same way before and after a restart: an internal request type whose
data is the raw JSON map. A raw result is stored under field names, with
`name__Org` aliases mapped to `name`, so an alias can't hide a newer value.

#### Sending

One change at a time, oldest first. Sending starts after `enqueue`, at startup, on
`notifyReconnected` and `notifyAppResumed`, and on a timer with the existing
backoff (1 s up to 5 min) while changes wait. It doesn't start while the app is
paused; a request already under way finishes. `notifyReconnected` and
`notifyAppResumed` send the queue first and refetch watched queries after it.

| Outcome | What happens |
|---|---|
| Accepted | The result is written to the cache, then the optimistic layer is removed, so nothing flickers. Query updates are applied to the cached lists, which are marked stale and refetched if watched. The row is deleted in the same save as the new records. |
| No answer: `NetworkException`, `TimeoutException`, `CertificateException`, HTTP 408, 429, 502, 503, 504 | The change stays first in line and sending stops until the next trigger. |
| Session ended: `RevokeTokenException`, `UnAuthorizedException` | The change stays. Sending stops until `switchAccount`. |
| Anything else, including GraphQL errors and HTTP 500 | Rejected: undone on screen, `done` fails, the row stays as `rejected`, and the next change is sent. |

The "no answer" test is the one `AuthLink` uses for token refreshes, moved to
`core/error.dart` and shared; 408 and 429 count only for the queue.

A rejected change stays until the app calls `retry()` (it goes to the back of the
line and is shown again) or `discard()`. A waiting change can be discarded unless
it is being sent.

**A change can be sent twice** if the connection drops after the server took it.
`OfflineOptions(idempotencyHeader: 'Idempotency-Key')` sends the change's random ID
in that header, the same on every attempt, for servers that check it. Without it,
an app-created item ID is what lets a server spot a repeated create.

#### Watching the queue

`client.pendingChanges` is a `Stream<List<PendingChange>>` that starts with the
current list. A `PendingChange` has `id`, `operationName`, `variables`,
`createdAt`, `attempts`, `state`, `error`, `retry()` and `discard()`.

#### Accounts

The package can't notice a logout: `TokenStorage` has one listener, and the app
owns it. So the app says who is signed in:

- `await client.switchAccount(userId)` after a login. The same account keeps
  everything and resumes sending. A different one deletes the cache and the queue
  before it completes.
- `await client.switchAccount(null)` on logout deletes both. An app that wants to
  warn about unsent changes checks `pendingChanges` first.
- When a session *expires*, nothing is deleted: sending stops and the unsent
  changes wait for the same user. An app must therefore not call
  `switchAccount(null)` from its revoke listener.
- `create` with the saved account loads its data; with another account it deletes
  it. With `null` while an account is saved (the app started after the session
  expired), the data is **locked**: not shown, not sent, not deleted. The client
  works without saving until `switchAccount` is called.
- An app without accounts always passes `null`, and nothing is ever deleted.

The docs must say in bold that an app with several users has to call it.

#### Storage interface

```dart
abstract interface class OfflineStore {
  Future<OfflineSnapshot> load();
  /// Applies every part of [batch], or none.
  Future<void> commit(OfflineBatch batch);
  Future<void> close();
}
```

A batch holds records to put and delete, write times, the kept fragment IDs, queue
rows to put and delete, and the account. `PersistentCache` collects changes as
`HiveCache` does and commits one batch at a time. `enqueue` and `switchAccount` wait
for their commit. A failed background commit goes to `onPersistError`, and the next
one includes what it missed. Core ships `MemoryOfflineStore` for tests.
`HiveCache` is unchanged and has no queue. One client owns a store: `create` throws
a `StateError` if another client in the same isolate has it open.

### Part 3 — `mk_graphql_sqlite` 0.1.0

A new workspace package with `SqliteStore.open(String path)`, on `sqlite3` ^3.9,
which bundles SQLite through build hooks. Android, iOS, macOS, Windows and Linux;
elsewhere `open` throws `UnsupportedError`. The app chooses the path.

- Tables: `records(key, json)`, `queries(key, written_at)`, `changes(...)` and
  `meta(name, value)`, in WAL mode. A batch is one transaction.
- `PRAGMA user_version` holds the table version. A separate cache version in `meta`
  lets a release drop cached records it can't read. **It never drops `changes`.**
- A database that can't be opened is renamed to `{path}.corrupt`, reported through
  `onCorrupt`, and replaced by an empty one. It isn't deleted: it may hold unsent
  changes.
- The data is not encrypted, like a Hive box today. The docs say so.
- `sqlite3` is synchronous. Commits run on the UI isolate if a 500-record batch
  takes under 8 ms on a mid-range phone, and on a background isolate otherwise.
  Measure before choosing.

It gets its own CI and publish workflow, like the inspector.

## Testing

- **Part 1:** a query with looping data, and another reaching the same entity, are
  served from memory and after a Hive reopen; the alias rule, with the existing
  `generator_e2e` cases; dispose, close and reopen keeps the data.
- **Part 2,** against `MemoryOfflineStore` and a fake server: each row of the
  outcome table; order; restart with changes waiting; a crash before and after the
  commit that deletes a row; two changes to one item, and to one list, where the first is rejected;
  a list refetched between enqueue and sending; `switchAccount` and `create` with the
  same, another and no account; a commit that fails.
- **Part 3:** the same store tests run against both stores; a batch that fails
  halfway leaves nothing behind; a corrupt file; a newer cache version keeps the
  queue.
- **End to end:** the example app gets an offline rename, and a restart test on a
  real SQLite file.

## Order of work

1. Part 1, released as 1.8.1.
2. Part 2, released as 1.9.0 (additive).
3. Part 3, released as 0.1.0 once 1.9.0 is on pub.dev.

## Left to the builder

Internal names, the exact table columns, how a batch is assembled, and the isolate
choice in part 3 by the measurement above.

## Calls made here, not by the user

- An expired session keeps unsent changes, locked until that user signs in again;
  only another account or a logout deletes them. (In conversation: "logout clears both".)
- No web in the first version.
- HTTP 500 counts as a rejection.
- The app must report account changes, because the package can't see them.
- `offline` changes four defaults, listed under "Turning it on".
