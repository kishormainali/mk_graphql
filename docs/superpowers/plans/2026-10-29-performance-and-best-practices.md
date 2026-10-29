# mk_graphql / mk_graphql_generator — Performance & Best-Practice Plan

Status: analysis-based draft (static read of code, not profiled). Items marked **[verify]** are suspected bugs/risks that need a failing test or measurement before being fixed.

Files reviewed: `client/client.dart`, `cache/{in_memory_cache,hive_cache,record_source}.dart`, `core/{request,request_key,retry_options}.dart`, `link/transport/{dio_link,batch_link}.dart`, `link/transform/typename_link.dart`, `pagination/paginator.dart`, generator `builder.dart`, `orchestrator/generator_orchestrator.dart`, `cache/generator_cache.dart`, benchmarks, CI.

What is already good (keep): identity-keyed print/typename caches, in-flight query dedup, single-flight token refresh, jittered retry, background-refetch concurrency cap + pause/resume, minimal Hive delta persistence, generator content-hash cache, isolate-pooled formatting, parse reuse between factory and build.

---

## Phase 0 — Correctness bugs that distort perf & behavior (do first)

| # | Finding | Where | Fix |
|---|---------|-------|-----|
| 0.1 **[verify]** | `future()` uses `firstWhere(!loading \|\| data != null \|\| hasErrors)`. With `optimisticResponse` the first emission is `loading:true, data != null` → `future()` returns the *optimistic* data and cancels the stream before the real response. | `client.dart` `future()` / `request()` | Skip `source == optimistic` in `future()`; wait for network/cache-final emission. Test: mutation with optimistic response resolves to server data. |
| 0.2 **[verify]** | `cache.removeOptimistic` runs after the switch, not in `finally`. If the consumer cancels (incl. 0.1) or a throw escapes, the optimistic layer leaks and keeps shadowing real data forever. | `client.dart:970` | Wrap in `try/finally`. |
| 0.3 **[verify]** | Request key uses `document.hashCode` (32-bit String hash). Collision risk is low but non-zero, and Dart doesn't guarantee `String.hashCode` is stable across runs/platforms — keys are persisted by `HiveCache`, so a restart may silently miss (or, on collision, mis-hit) cached queries. | `core/request_key.dart` | Use a stable digest (e.g. FNV-1a 64 or sha1 of the printed document) computed once per document instance (Expando). |
| 0.4 | `_isMutation`/`_isSubscription`/`_operationIs` re-walk document definitions on every request (several times per call). | `client.dart` | Memoize operation type per `DocumentNode` identity (Expando), same pattern as the print cache. |

## Phase 1 — Client cache: biggest perf + GraphQL-best-practice gap

Current model: one `ROOT_QUERY:<key>` record per (operation, vars); entities normalized by `__typename:id`; **any** write bumps a global `_version` that invalidates every memoized read; watchers fire only for the exact request key that was written.

| # | Problem | Impact | Proposal |
|---|---------|--------|----------|
| 1.1 | **Mutation results are never normalized into the cache** (`_resolveFetchPolicy` forces `noCache` for mutations). A mutation returning the updated `User` doesn't update any query showing that user. | Stale UI; forces manual `invalidateQueries` (extra network) — the #1 GraphQL client best practice (automatic normalized updates) is missing. | Write mutation/subscription *result entities* into the store (not under a ROOT_QUERY key), then notify dependents. Keep "no cached mutation result" semantics. |
| 1.2 | `writeFragment`/entity writes don't notify watchers; watchers are keyed per request only. | Entity changes from mutations/subscriptions don't reach `watchQuery` streams. | Track per-query dependency set (entity keys touched on denormalize); on entity write, notify only queries whose deps intersect. |
| 1.3 | Global `_version` invalidates all memoized reads on any write; `_notifyWatchers` re-denormalizes the whole tree + `parseData`. | O(total watchers × result size) per write; hurts big lists. | Replace with per-record dirty set + dependency graph from 1.2 (the code comment already flags this as the intended improvement). Skip emit when denormalized result is structurally unchanged (`DeepCollectionEquality` or version-per-subtree). |
| 1.4 | `RecordSource.set` shallow-merges per entity; nested non-entity objects (and lists) are replaced wholesale. Queries with different selection sets for the same entity are fine, but nested embedded objects lose sibling fields. | Silent data loss with partial selections. | Configurable merge via type policies (see 1.6): default deep-merge for embedded objects, replace for lists. |
| 1.5 | Field arguments aren't part of the stored field key: `items(first:10)` vs `items(first:20)` inside an *entity* both write field `items`. Only root-level separation by request key exists. | Wrong data when the same entity has args-dependent fields (e.g. `user.posts(status: DRAFT)`). | Store fields as `name({sorted args})` (Apollo-style storeFieldName) — needs the selection AST at normalize time (we have `documentNode`). |
| 1.6 | `KeyGetter` is `__typename + id/_id` only; no per-type `keyFields`, no way to exclude non-entities, no `merge`/`read` policies. Dangling ref → `_denormalize` returns `null` silently. | Wrong identity for composite keys; hard-to-debug nulls. | `TypePolicies` map: `keyFields`, `merge`, optional `read`. On missing ref treat query as incomplete → cache miss (refetch) rather than partial data. |
| 1.7 | `fetchMore` uses `deepMergeJson` which concatenates *every* list (including non-paginated nested lists) and re-parses the whole merged result. | Duplicates; O(n) reparse per page. | Merge only the connection field identified by caller (`pagination` helpers already know it); dedupe by cache key. |
| 1.8 | `matchingQueryKeys` scans all keys with `startsWith`; fine now, O(keys) per invalidate. | Minor. | Index `operationName → keys`, `typename → keys` (maintained in `writeQuery`/`evict`). |
| 1.9 | Hive hydrates the **entire** box eagerly at `open`; every `ROOT_QUERY` stamped "epoch 0" (always stale → every cacheFirst refetches after restart). | Slow cold start with big caches; stale-while-revalidate means restart always costs a request per query. | Persist `writtenAt` alongside records; hydrate lazily or cap size (LRU / `maxEntries` / TTL purge); version the on-disk schema to drop incompatible keys (ties to 0.3). |

## Phase 2 — Transport & client pipeline

| # | Finding | Proposal |
|---|---------|----------|
| 2.1 | `BatchLink` exists but isn't reachable from `GraphQLClient` factory; it also ignores per-request headers/cancel tokens and always POSTs. | Expose `batch: BatchOptions(...)` on the client; carry headers (group by identical header set), support cancel, dedupe before batching. |
| 2.2 | No **persisted queries / APQ**; every request sends the full printed document. `useGETForQueries` exists in `DioLink` but isn't surfaced on `GraphQLClient`. | Add `PersistedQueryLink` (sha256 hash; fallback on `PersistedQueryNotFound`), plus client flags `useGETForQueries`/`persistedQueries`. Hash is computed once per document (Expando). Big payload + CDN-cacheability win. |
| 2.3 | JSON decode of large responses happens on the UI isolate (Dio default transformer). | Opt-in `Transformer` using `compute`/`Isolate.run` above a size threshold (Dio supports `BackgroundTransformer`), plus off-isolate `parseData` for big payloads (optional). |
| 2.4 | No `@defer` / `@stream` (multipart/mixed incremental delivery). | Later/optional: `IncrementalDeliveryLink`; low priority until servers in use support it. |
| 2.5 | `request()` returns `loading: true` for fresh-but-stale `cacheFirst` and then fetches inline — callers on `future()` wait for network. | Document, and add `staleWhileRevalidate` return mode so `future()` can return cache and refresh in background. |
| 2.6 | `_inFlight` dedup is skipped whenever a `CancelToken` is supplied (even if each caller has a different token). | Ref-count dedup entries with per-caller cancellation (cancel underlying request only when all subscribers cancel). |
| 2.7 | `defaultFetchPolicy = noCache`, `defaultStaleTime = 0` ⇒ the cache is off by default and, when turned on, always revalidates. | Keep defaults for compat in 1.x; document recommended config (`cacheFirst`, `staleTime` 30–60 s) and consider changing in 2.0. |
| 2.8 | Error handling: `ErrorPolicy.none` throws away partial data; no `all`-style partial rendering for `future()`. Check `ErrorPolicy.all` path returns data+errors accessible to callers. **[verify]** | Expose `GraphQLResponse` from a `futureResponse()` helper. |
| 2.9 | Subscriptions: WS has heartbeat/reconnect; **graphql-ws vs legacy subscriptions-transport-ws** negotiation and `Sec-WebSocket-Protocol` handling should be confirmed. **[verify]** | Test against `graphql-ws` + Apollo Server; add dedupe of identical concurrent subscriptions (refcounted). |

## Phase 3 — Generator performance

| # | Finding | Proposal |
|---|---------|----------|
| 3.1 ✅ | **Schema is re-read and re-parsed for every operation file** (`ParsedGraphQLDocument.parse(schemaContent)` in `_resolveGenerationContext`), and the full schema text is part of every file's cache key (sha256 over schema + file per file). | Parse schema once per builder instance (memoize by content hash); key the cache on a schema fingerprint + only the *schema subset the file uses* (types referenced) so an unrelated schema change doesn't invalidate every operation. |
| 3.2 | ~~Formatting spawns isolates per input file — pure overhead for small files.~~ **Measured, premise wrong:** forcing in-process formatting was *slower* (small feature file 2.6 → 4.1 ms; 20-op cycle 85 → 112 ms). The isolate pool already wins even for small bundles. **No change.** Remaining idea: skip `DartFormatter` for `build_to: source` files that freezed/json_serializable regenerate anyway. | — |
| 3.3 | Builder factory does synchronous recursive `listSync` + `readAsStringSync` + parse of every `.graphql` file, and `build()` reads the schema with `dart:io` `File` as a fallback — this bypasses build_runner's asset graph so **schema edits may not trigger rebuilds in `watch`**. **[verify]** | Declare the schema as an explicit input (`buildStep.readAsString` with `AssetId`, `build_extensions` / `runs_before` ordering, or a two-phase builder: schema builder → operations builder). Use `Glob` via `buildStep.findAssets` for discovery. |
| 3.4 | Chain: our builder → `freezed` → `json_serializable` for every operation (3 generator passes, thousands of tiny classes). | Offer a mode that emits plain `final class` + hand-rolled `fromJson/toJson/==/hashCode` (or `json_serializable` only) — removes freezed dependency and one build phase; likely the largest wall-clock win for big schemas. Keep freezed mode as default. |
| 3.5 | **Fragments only resolve within the same file** (`ctx.parsed.fragments`). Colocated fragments across files — a core GraphQL best practice — aren't supported. | Two-pass: collect fragments project-wide (fingerprinted), generate one shared model per fragment. |
| 3.6 | No schema **validation** of operations (unknown field, wrong arg type, missing required var) at generation time. `_inferScalarType(fieldName)` falls back to name heuristics when schema is absent. | Validate documents against the schema with `gql`'s validation visitor or a small custom pass; **fail the build** with file/line errors instead of heuristics. Make schema mandatory (or heuristics opt-in). |
| 3.7 | Generated output is `build_to: source` with per-operation directories (`generated/<op>/<op>_var.dart` …). Many tiny files and a large root barrel formatted as one file. | Option to emit one file per operation file (part files), or per-op file combining vars+model+req to cut file count & analyzer work. |
| 3.8 | Introspection → SDL exists (`bin/introspect.dart`) but no `--watch`/hash check to skip regeneration when schema is unchanged. | Write schema only when content changed (avoid cascading rebuild); optional CI "schema drift" check. |
| 3.9 | Generated code best-practice: `__typename` + `@skip/@include` handling, `@oneOf`, custom-scalar adapters, `Optional<T>` for nullable-vs-absent inputs. Confirm what's supported. **[verify]** | Gap-list vs spec (Oct 2021 + `@oneOf`, `@specifiedBy`). Add `Value<T>`-style wrapper for "omit vs null" input semantics. |

## Phase 4 — Measurement, tests, tooling (enables everything above)

1. Extend `benchmark/` before changing anything: client — cache write/read at 1k/10k entities, N watchers × 1 write, large list `fetchMore`, JSON decode on UI isolate (frame time via `flutter_test` `benchmark` or `integration_test`); generator — 10/100/500 operation files with a 2k-type schema, cold vs incremental, with/without freezed. Record baselines in `benchmark/BASELINE.md`.
2. Add regression tests for every **[verify]** item (write the failing test first).
3. CI: run benchmarks on a schedule (not per-PR), publish deltas; add `dart pub publish --dry-run` and a `build_runner` integration test against `example/`.
4. Public docs: "Recommended production config" (cacheFirst + staleTime + retry + pauseResume + APQ), migration notes.

## Suggested sequencing

1. **v1.5 (patch/minor, low risk):** Phase 0, 0.3 key stability, 2.7 docs, 3.1, 3.2, 3.8, benchmark baselines (Phase 4.1–4.2).
2. **v1.6:** 1.1–1.3 (mutation normalization + dependency-graph notifications), 1.8, 1.9, 2.1, 2.2, 3.3, 3.6.
3. **v2.0 (breaking):** 1.4–1.6 (field-arg keys, type policies, incomplete-read semantics), cache defaults (2.7), 3.4 / 3.5 / 3.7 generator output changes.
4. **Later:** 2.3 off-isolate decode, 2.4 `@defer/@stream`.

## Open questions (need owner decision)

- Is a breaking v2.0 acceptable for cache storage-key format (needed for 0.3, 1.5, 1.6)?
- Is dropping hard `freezed` dependency (3.4) desired, or keep as an option only?
- Which server(s) are you targeting (Apollo, Hasura, graphql-yoga, Hot Chocolate)? Determines priority of APQ, graphql-ws, `@defer`.

## Progress log

- **Phase 0 (0.1–0.4)** done: optimistic-response fixes, stable request key, memoized operation type.
- **1.1 + 1.2** done: mutation/subscription results normalized into the cache (opt-in `ResultWritingCache`), dependency-tracked watcher notification, `writeFragment` notifies.
- **1.8** done (query-key index). **1.9** partly: opt-in `HiveCache(persistTimestamps)`; size cap / lazy hydration not done.
- **3.1** done: `SchemaMemo` parses/hashes a schema once per build; cache version v17. Benchmark (40 small feature files vs a 10 KB schema): 4.17 → 2.55 ms/file; larger schemas gain more.
- **3.2** measured and dropped (see table).
- **3.3** resolved as a warning: a schema under `lib/` is already tracked by build_runner; only a schema outside the build's sources was untracked, and the builder now says so once per build.
- **3.6** done: `validate: error|warn|off` (default `error`) checks fields, arguments, required arguments, variable/fragment types and unions against the schema (`extend type`, custom root names and feature-file types supported). Zero false positives on the example app and benchmark fixtures.
