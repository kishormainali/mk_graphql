import 'dart:async';

import 'package:collection/collection.dart';
import 'package:hive_ce/hive_ce.dart';
import '../core/request.dart';
import 'cache.dart';
import 'in_memory_cache.dart';

/// A [Cache] that persists the normalized record store to a Hive [Box] so
/// it survives app restarts, while keeping every read/write on the fast
/// in-memory [InMemoryCache] path — the box is only a durable mirror,
/// updated in the background after each mutation.
///
/// Hive must already be initialized by the app (e.g. via `hive_ce_flutter`'s
/// `Hive.initFlutter()`, or plain `hive_ce`'s `Hive.init(path)`) before
/// calling [open] — this package stays storage-path-agnostic, consistent
/// with it never touching Flutter lifecycle/connectivity APIs elsewhere.
class HiveCache implements Cache, ResultWritingCache {
  HiveCache._(
    this._delegate,
    this._box,
    this._onPersistError,
    this._persistTimestamps,
  );

  /// Box key holding every query's write time when `persistTimestamps` is on.
  /// Reserved: never treated as a record on hydration.
  static const _writtenAtKey = '__mk_graphql_written_at__';

  /// Box key holding the ids stored with [writeFragment]. Reserved, and
  /// absent from boxes written by versions that never freed records.
  static const _retainedKey = '__mk_graphql_retained__';

  final InMemoryCache _delegate;
  final Box<Map> _box;
  final void Function(Object error, StackTrace stackTrace)? _onPersistError;
  final bool _persistTimestamps;

  /// The write times as of the last successful persist (see
  /// [_persistTimestamps]).
  Map<String, int> _lastWrittenAt = {};

  /// The [_retainedKey] ids as of the last successful persist; null when the
  /// box has none yet.
  Set<String>? _lastRetained;

  bool _persistScheduled = false;

  /// The latest save. Saves run one at a time: each one diffs against what
  /// the previous one finished writing.
  Future<void> _persisting = Future.value();

  /// The record instance persisted under each key as of the last successful
  /// persist. [RecordSource.set] always installs a brand-new [Map] instance
  /// whenever a key is touched (see its source), so a key whose record is
  /// still `identical()` to the one captured here has not changed since —
  /// letting [_schedulePersist] write only the records that actually
  /// changed instead of dumping and rewriting the whole box on every batch.
  Map<String, Map<String, dynamic>> _lastPersisted = {};

  /// Opens (creating if needed) the Hive box named [boxName], hydrates a
  /// fresh [InMemoryCache] from its contents, and returns a ready
  /// [HiveCache].
  ///
  /// By default a hydrated query counts as arbitrarily old, so it is always
  /// revalidated after a restart. With [persistTimestamps] each query's real
  /// write time is stored too, and a hydrated query stays fresh for the rest
  /// of its `staleTime` — saving the startup refetch for data that is still
  /// recent. Off by default because it trusts the device clock.
  static Future<HiveCache> open({
    required String boxName,
    KeyGetter? keyGetter,
    void Function(Object error, StackTrace stackTrace)? onPersistError,
    bool persistTimestamps = false,
  }) async {
    final box = await Hive.openBox<Map>(boxName);
    final delegate = InMemoryCache(keyGetter: keyGetter);
    final seedData = <String, Map<String, dynamic>>{
      for (final key in box.keys)
        if (key != _writtenAtKey && key != _retainedKey)
          key as String: Map<String, dynamic>.from(box.get(key)!),
    };
    final storedWrittenAt = persistTimestamps
        ? box.get(_writtenAtKey)?.cast<String, int>()
        : null;
    final storedRetained = box.get(_retainedKey)?.keys.cast<String>().toSet();
    delegate.seed(
      seedData,
      writtenAt: storedWrittenAt,
      retained: storedRetained,
    );
    final cache = HiveCache._(delegate, box, onPersistError, persistTimestamps);
    cache._lastPersisted = Map.of(delegate.exportAll());
    cache._lastRetained = storedRetained;
    delegate.onGarbageCollected = cache._schedulePersist;
    if (persistTimestamps) {
      cache._lastWrittenAt = Map.of(storedWrittenAt ?? const {});
    }
    return cache;
  }

  void _schedulePersist() {
    if (_persistScheduled) return;
    _persistScheduled = true;
    _persisting = _persisting.then(
      (_) => _persist(),
      onError: (_) => _persist(),
    );
  }

  Future<void> _persist() async {
    _persistScheduled = false;
    try {
      final snapshot = _delegate.exportAll();

      final toPut = <String, Map<String, dynamic>>{};
      for (final entry in snapshot.entries) {
        if (!identical(_lastPersisted[entry.key], entry.value)) {
          toPut[entry.key] = entry.value;
        }
      }
      final toDelete = _lastPersisted.keys
          .where((key) => !snapshot.containsKey(key))
          .toList();

      // Before the records, so an interrupted persist can't leave a
      // fragment that looks like garbage on the next start.
      final retained = _delegate.exportRetained();
      if (!const SetEquality<String>().equals(retained, _lastRetained)) {
        await _box.put(_retainedKey, {for (final id in retained) id: true});
        _lastRetained = retained;
      }
      if (toPut.isNotEmpty) await _box.putAll(toPut);
      if (toDelete.isNotEmpty) await _box.deleteAll(toDelete);

      if (_persistTimestamps) {
        final writtenAt = _delegate.exportWrittenAt();
        if (!const DeepCollectionEquality().equals(writtenAt, _lastWrittenAt)) {
          await _box.put(_writtenAtKey, writtenAt);
          _lastWrittenAt = writtenAt;
        }
      }

      _lastPersisted = Map.of(snapshot);
    } catch (e, st) {
      _onPersistError?.call(e, st);
    }
  }

  @override
  TData? readQuery<TData, TVars>(GraphQLRequest<TData, TVars> request) =>
      _delegate.readQuery(request);

  @override
  void writeQuery<TData, TVars>(
    GraphQLRequest<TData, TVars> request,
    TData data,
  ) {
    _delegate.writeQuery(request, data);
    _schedulePersist();
  }

  @override
  void writeResult<TData, TVars>(
    GraphQLRequest<TData, TVars> request,
    TData data,
  ) {
    _delegate.writeResult(request, data);
    _schedulePersist();
  }

  @override
  Map<String, dynamic>? readFragment({
    required String id,
    required String fragmentName,
  }) => _delegate.readFragment(id: id, fragmentName: fragmentName);

  @override
  void writeFragment({required String id, required Map<String, dynamic> data}) {
    _delegate.writeFragment(id: id, data: data);
    _schedulePersist();
  }

  @override
  void evict(String key) {
    _delegate.evict(key);
    _schedulePersist();
  }

  @override
  void evictQuery<TData, TVars>(GraphQLRequest<TData, TVars> request) {
    _delegate.evictQuery(request);
    _schedulePersist();
  }

  @override
  void clear() {
    _delegate.clear();
    _schedulePersist();
  }

  @override
  Stream<TData?> watchQuery<TData, TVars>(
    GraphQLRequest<TData, TVars> request,
  ) => _delegate.watchQuery(request);

  @override
  void recordOptimistic<TData, TVars>(
    GraphQLRequest<TData, TVars> request,
    TData data,
  ) => _delegate.recordOptimistic(request, data);

  @override
  void removeOptimistic(String requestId) =>
      _delegate.removeOptimistic(requestId);

  @override
  DateTime? writtenAt<TData, TVars>(GraphQLRequest<TData, TVars> request) =>
      _delegate.writtenAt(request);

  @override
  Iterable<String> matchingQueryKeys({
    List<String>? operationNames,
    List<String>? types,
  }) =>
      _delegate.matchingQueryKeys(operationNames: operationNames, types: types);

  /// Finishes pending saves, then closes the underlying Hive box. Call when
  /// the [GraphQLClient] that owns this cache is disposed.
  Future<void> close() async {
    try {
      do {
        await _persisting;
      } while (_persistScheduled);
    } finally {
      await _box.close();
    }
  }
}
