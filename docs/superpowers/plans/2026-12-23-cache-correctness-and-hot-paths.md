# Cache correctness and hot paths

Findings were reproduced with throwaway tests unless marked *(read, not tested)*. Timings: debug mode, one Mac; only relative sizes matter.

## Phase 1: cache bugs (patch)

- [x] **Optimistic data survives rollback.** `recordOptimistic` normalized nested entities into the base store. Write them to the layer, merge layers over base records on read, notify dependents on record and on removal.
- [x] **Circular data.** `User:1 -> User:2 -> User:1` overflowed the stack: reads were a miss, and `HiveCache.open` threw. Detect the cycle and treat it as a miss; `seed` collects typenames without denormalizing.
- [x] **Nested plain objects after a Hive reopen** (found while fixing the above). `users { nodes { ... } }` came back as raw `__ref` maps, because Hive returns nested maps as `Map<dynamic, dynamic>`.

## Phase 2: wasted work (patch)

- [x] **`LoggerLink` in release builds** pretty-printed every response, then `Logger.boxed` dropped it (about 5 ms for 213 KB with full debug logging). Return first.
- [x] **Inspector redaction** rebuilt its regexes for every JSON key (16.6 ms for 213 KB). Remember the verdict per key within one walk. Now 0.87 ms.

## Phase 3: cache behaviour (minor)

- [x] `writeQuery` notifies watchers of other queries that share a changed entity (`_notifyDependents`), as mutations already do.
- [x] Embedded objects with the same `__typename` merge, otherwise the item above would push one query's missing fields to another's watchers.
- [x] Free records no query reaches when queries are evicted. 5,000 records remained after evicting all 50 test queries. `HiveCache` persists scan the whole store: 1.3 ms at 100 records, 9.7 ms at 50,000. Decided: `writeFragment` records are kept, `writeResult` ones are not. Cleanup takes 3 ms at 10,000 records and 17 ms at 50,000, once per burst of evictions.

## Phase 4: v2.0 only (not started)

- [ ] Store fields by selection and arguments. `posts(first: 10)` and `posts(first: 20)` on one entity share a field today *(read, not tested)*. Also makes circular data cacheable. Breaks the storage format.

## Noticed, not changed

- `client_test.dart`, "dispose() cancels pending GC and refetchInterval timers", is flaky under CPU load: 9 failures in 1,000 runs, the same on `2e5c1ea`.

## Not planned

- Per-record read invalidation: re-reading 2,000 items takes 0.4 ms.
- Off-isolate JSON decode: Dio's default transformer already does it from 50 KB.
- Generator: formatting dominates and the cache works (schema 65 ms to 1.6 ms). `freezed`/`json_serializable` time was not measured.
