import 'dart:async';

import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

import '../core/request.dart';
import '../core/request_key.dart';
import 'cache.dart';
import 'record_source.dart';
import 'selection.dart';

/// Normalized in-memory cache store.
class InMemoryCache implements Cache, ResultWritingCache {
  final RecordSource _store = RecordSource();
  final Map<String, RecordSource> _optimisticLayers = {};
  final KeyGetter _keyGetter;

  final Map<String, DateTime> _writtenAt = {};
  final Map<String, Set<String>> _queryTypenames = {};

  /// Inverted indexes over the written query keys — operation name -> keys
  /// and `__typename` -> keys — so [matchingQueryKeys] is a lookup instead of
  /// a scan of every cached query. Maintained only by [_trackQuery]/
  /// [_untrackQuery], alongside [_writtenAt] and [_queryTypenames].
  final Map<String, Set<String>> _keysByOperation = {};
  final Map<String, Set<String>> _keysByType = {};

  final _watchers = <String, Set<StreamController<dynamic>>>{};

  /// Bumped by every call that can change what [_getRecord]/[_readSelected]
  /// would produce for *any* key — [writeQuery], [writeFragment], [evict],
  /// [clear], [recordOptimistic], [removeOptimistic]. [_readCache] entries
  /// are stamped with the version current when they were computed, so a
  /// stale entry (anything written since) is never served — this is
  /// deliberately coarse (any write anywhere invalidates every cached read,
  /// not just reads of records that write actually touched), trading away
  /// some cache hits a precise per-record dependency graph would keep, for
  /// a scheme simple enough to be confident is never wrong. A real per-
  /// record invalidation graph is a legitimate future improvement, not a
  /// correctness requirement this trades away.
  int _version = 0;

  /// Per-query-key memo of [readQuery]'s already-denormalized-and-parsed
  /// result, valid only while [_ReadCacheEntry.version] still matches
  /// [_version]. Skips a full denormalize + [GraphQLRequest.parseData] walk
  /// for two routine cases: several [GraphQLClient.watchQuery] subscribers
  /// attaching to the same key back-to-back with no write in between (each
  /// otherwise independently denormalizes from scratch), and this class's
  /// own [watchQuery] computing an initial value that a caller going
  /// through `GraphQLClient.watchQuery` immediately recomputes itself (see
  /// that method's doc comment) — with this, the second computation is
  /// close to free instead of a second full walk.
  final Map<String, _ReadCacheEntry> _readCache = {};

  /// Record keys (`ROOT_QUERY:<key>` plus every entity it referenced) the
  /// last read of each query key walked — what [writeResult]/[writeFragment]
  /// intersect with the records they changed to find the watchers to notify.
  final Map<String, Set<String>> _queryDeps = {};

  /// The request behind each key in [_watchers], so a dependency-driven
  /// notification can re-read it.
  final Map<String, GraphQLRequest> _watchedRequests = {};

  /// Ids the app stored itself with [writeFragment]: kept by [_collectGarbage]
  /// even when no query references them.
  final Set<String> _retained = {};

  bool _gcScheduled = false;

  /// Called after [_collectGarbage] removed records, so [HiveCache] can
  /// remove them from disk too.
  @internal
  void Function()? onGarbageCollected;

  static const _deepEquals = DeepCollectionEquality();

  InMemoryCache({KeyGetter? keyGetter})
    : _keyGetter = keyGetter ?? defaultKeyGetter;

  static String? defaultKeyGetter(Map<String, dynamic> data) {
    if (data.containsKey('__typename')) {
      final typename = data['__typename'];
      if (data.containsKey('id') && data['id'] != null) {
        return '$typename:${data['id']}';
      }
      if (data.containsKey('_id') && data['_id'] != null) {
        return '$typename:${data['_id']}';
      }
    }
    return null;
  }

  @override
  TData? readQuery<TData, TVars>(GraphQLRequest<TData, TVars> request) =>
      _readEntry(request)?.data as TData?;

  _ReadCacheEntry? _readEntry(GraphQLRequest request) {
    final key = computeRequestKey(request);

    final cached = _readCache[key];
    if (cached != null && cached.version == _version) return cached;

    final queryKey = 'ROOT_QUERY:$key';
    final rootRecord = _getRecord(queryKey);
    if (rootRecord == null) {
      _readCache.remove(key);
      _queryDeps.remove(key);
      return null;
    }

    try {
      final deps = <String>{queryKey};
      final root = RecordSource.isRef(rootRecord)
          ? _getRecord(RecordSource.getRefId(rootRecord))
          : rootRecord;
      final denormalized = _readSelected(
        rootRecord,
        _selectionFor(request, root),
        deps,
      );
      final data = request.parseData(denormalized);
      _queryDeps[key] = deps;
      return _readCache[key] = _ReadCacheEntry(_version, data, denormalized);
    } catch (_) {
      return null;
    }
  }

  /// The root selection of [request], or null if [root] has none of its
  /// response keys: hand-written requests may return data their document
  /// doesn't describe.
  Selection? _selectionFor(GraphQLRequest request, Map? root) {
    final selection = Selection.of(request);
    final describes =
        selection?.fields.keys.any(
          (k) => k != '__typename' && (root?.containsKey(k) ?? false),
        ) ??
        false;
    return describes ? selection : null;
  }

  @override
  void writeQuery<TData, TVars>(
    GraphQLRequest<TData, TVars> request,
    TData data,
  ) {
    final key = computeRequestKey(request);
    final queryKey = 'ROOT_QUERY:$key';
    final json = _dataToJson(data);

    if (json is Map<String, dynamic>) {
      // Collected during the same walk that builds [normalized] (see
      // _normalize/_normalizeValue's `typenames` parameter) rather than by
      // denormalizing it again afterwards purely to re-walk it for
      // __typename — a write with a large nested/paginated response
      // otherwise pays for two full tree walks where one already visits
      // every field.
      final typenames = <String>{};
      // Only worth comparing records when someone could be told about it.
      final changed = _watchers.isEmpty ? null : <String>{};
      final normalized = _normalize(
        json,
        _selectionFor(request, json),
        typenames,
        changed,
      );
      _store.set(queryKey, normalized);
      _trackQuery(key, DateTime.now(), typenames);
      _version++;
      _notifyWatchers(request);
      if (changed != null) _notifyDependents(changed, except: key);
    }
  }

  @override
  Map<String, dynamic>? readFragment({
    required String id,
    required String fragmentName,
  }) {
    final record = _getRecord(id);
    if (record == null) return null;
    try {
      return _denormalize(record);
    } on _CircularDataException {
      return null;
    }
  }

  @override
  void writeFragment({required String id, required Map<String, dynamic> data}) {
    final changed = <String>{};
    final normalized = _normalize(data, null, null, changed);
    // An entity-shaped [data] was already stored under its own key and came
    // back as a ref — storing that ref under [id] would only add a junk
    // `__ref` field to the record.
    if (!RecordSource.isRef(normalized)) {
      final before = _store.get(id);
      _store.set(id, normalized);
      if (!_deepEquals.equals(before, _store.get(id))) changed.add(id);
    }
    _retained.add(
      RecordSource.isRef(normalized) ? RecordSource.getRefId(normalized) : id,
    );
    _version++;
    _notifyDependents(changed);
  }

  @override
  void writeResult<TData, TVars>(
    GraphQLRequest<TData, TVars> request,
    TData data,
  ) {
    final json = _dataToJson(data);
    if (json is! Map<String, dynamic>) return;
    final changed = <String>{};
    _normalize(json, _selectionFor(request, json), null, changed);
    if (changed.isEmpty) return;
    _version++;
    _notifyDependents(changed);
  }

  /// Re-reads and re-emits every watched query whose last read touched a
  /// record in [changed] — and only if what it reads actually differs from
  /// what it last read. [except] is a query key that was already notified.
  ///
  /// Callers bump [_version] first.
  void _notifyDependents(Set<String> changed, {String? except}) {
    if (changed.isEmpty) return;
    for (final entry in _watchers.entries.toList()) {
      final key = entry.key;
      if (key == except) continue;
      final deps = _queryDeps[key];
      final request = _watchedRequests[key];
      if (deps == null || request == null || !deps.any(changed.contains))
        continue;

      final previous = _readCache[key];
      final next = _readEntry(request);
      if (next == null) {
        // Rolled back to nothing: only the optimistic layer held this query.
        if (_getRecord('ROOT_QUERY:$key') == null) {
          for (final controller in entry.value.toList()) {
            controller.add(null);
          }
        }
        continue;
      }
      // Equal data with different JSON: the record gained a field this query
      // doesn't select.
      if (previous != null &&
          (previous.data == next.data ||
              _deepEquals.equals(previous.json, next.json))) {
        continue;
      }
      for (final controller in entry.value.toList()) {
        controller.add(next.data);
      }
    }
  }

  @override
  void evict(String key) {
    _store.delete(key);
    _retained.remove(key);
    if (key.startsWith('ROOT_QUERY:')) {
      final requestKey = key.substring('ROOT_QUERY:'.length);
      _untrackQuery(requestKey);
      _readCache.remove(requestKey);
      _queryDeps.remove(requestKey);
    }
    _version++;
    _scheduleGarbageCollection();
  }

  /// One pass per burst of evictions (`invalidateQueries` evicts in a loop).
  void _scheduleGarbageCollection() {
    if (_gcScheduled) return;
    _gcScheduled = true;
    scheduleMicrotask(() {
      _gcScheduled = false;
      _collectGarbage();
    });
  }

  /// Deletes every record that no cached query, [writeFragment] record or
  /// optimistic layer reaches.
  // ponytail: walks the whole store; collect incrementally if caches of
  // 50k+ records evict often.
  void _collectGarbage() {
    final reachable = _reachableRecords();
    final garbage = _store
        .toMap()
        .keys
        .where((key) => !reachable.contains(key))
        .toList();
    if (garbage.isEmpty) return;
    garbage.forEach(_store.delete);
    onGarbageCollected?.call();
  }

  Set<String> _reachableRecords() {
    final layers = [for (final l in _optimisticLayers.values) l.toMap()];
    final reachable = <String>{
      ..._store.toMap().keys.where((key) => key.startsWith('ROOT_QUERY:')),
      ..._retained,
      for (final layer in layers) ...layer.keys,
    };
    final pending = <dynamic>[
      for (final key in reachable) _store.get(key),
      for (final layer in layers) ...layer.values,
    ];
    while (pending.isNotEmpty) {
      final value = pending.removeLast();
      if (RecordSource.isRef(value)) {
        final id = RecordSource.getRefId(value);
        if (reachable.add(id)) pending.add(_store.get(id));
      } else if (value is Map) {
        pending.addAll(value.values);
      } else if (value is List) {
        pending.addAll(value);
      }
    }
    return reachable;
  }

  @override
  void evictQuery<TData, TVars>(GraphQLRequest<TData, TVars> request) {
    final queryKey = 'ROOT_QUERY:${computeRequestKey(request)}';
    evict(queryKey);
    _notifyWatchers(request);
  }

  @override
  void clear() {
    _store.clear();
    _optimisticLayers.clear();
    _retained.clear();
    _writtenAt.clear();
    _queryTypenames.clear();
    _keysByOperation.clear();
    _keysByType.clear();
    _readCache.clear();
    _queryDeps.clear();
    _version++;
  }

  @override
  Stream<TData?> watchQuery<TData, TVars>(
    GraphQLRequest<TData, TVars> request,
  ) {
    final key = computeRequestKey(request);
    final controller = StreamController<TData?>.broadcast();

    _watchers
        .putIfAbsent(key, () => {})
        .add(controller as StreamController<dynamic>);
    _watchedRequests[key] = request;

    controller.onCancel = () {
      _watchers[key]?.remove(controller);
      if (_watchers[key]?.isEmpty ?? false) {
        _watchers.remove(key);
        _watchedRequests.remove(key);
      }
    };

    // Emit initial value.
    final initialData = readQuery(request);
    // NOTE: this add() is currently unreachable for callers going through
    // GraphQLClient.watchQuery — its own listener isn't attached to this
    // broadcast stream yet when this fires, so the event is silently
    // dropped, and client.dart works around it by seeding its outer
    // controller itself (`controller.add(cache.readQuery(req))` inside its
    // onListen). If this drop is ever "fixed" here in isolation,
    // GraphQLClient.watchQuery will start double-emitting its first value —
    // fix both together, or remove the client-side seed workaround first.
    controller.add(initialData);

    return controller.stream;
  }

  @override
  void recordOptimistic<TData, TVars>(
    GraphQLRequest<TData, TVars> request,
    TData data,
  ) {
    final layer = RecordSource();
    final queryKey = 'ROOT_QUERY:${computeRequestKey(request)}';
    final json = _dataToJson(data);

    if (json is Map<String, dynamic>) {
      final normalized = _normalize(
        json,
        _selectionFor(request, json),
        null,
        null,
        layer,
      );
      layer.set(queryKey, normalized);
      _optimisticLayers[request.requestId] = layer;
      _version++;
      _notifyWatchers(request);
      _notifyDependents(layer.toMap().keys.toSet());
    }
  }

  @override
  void removeOptimistic(String requestId) {
    final layer = _optimisticLayers.remove(requestId);
    if (layer == null) return;
    _version++;
    _notifyDependents(layer.toMap().keys.toSet());
  }

  @override
  DateTime? writtenAt<TData, TVars>(GraphQLRequest<TData, TVars> request) =>
      _writtenAt[computeRequestKey(request)];

  @override
  Iterable<String> matchingQueryKeys({
    List<String>? operationNames,
    List<String>? types,
  }) {
    if (operationNames == null && types == null) return const [];
    final matches = <String>{};
    for (final name in operationNames ?? const <String>[]) {
      matches.addAll(_keysByOperation[name] ?? const <String>{});
    }
    for (final type in types ?? const <String>[]) {
      matches.addAll(_keysByType[type] ?? const <String>{});
    }
    return matches.toList();
  }

  /// Records that [key]'s result was written at [at] and touched
  /// [typenames], replacing whatever was tracked for it before.
  void _trackQuery(String key, DateTime at, Set<String> typenames) {
    _untrackQuery(key);
    _writtenAt[key] = at;
    _queryTypenames[key] = typenames;
    _keysByOperation.putIfAbsent(_operationNameOf(key), () => {}).add(key);
    for (final type in typenames) {
      _keysByType.putIfAbsent(type, () => {}).add(key);
    }
  }

  void _untrackQuery(String key) {
    _writtenAt.remove(key);
    final typenames = _queryTypenames.remove(key);
    _removeFromIndex(_keysByOperation, _operationNameOf(key), key);
    if (typenames != null) {
      for (final type in typenames) {
        _removeFromIndex(_keysByType, type, key);
      }
    }
  }

  static void _removeFromIndex(
    Map<String, Set<String>> index,
    String bucket,
    String key,
  ) {
    final keys = index[bucket];
    if (keys == null) return;
    keys.remove(key);
    if (keys.isEmpty) index.remove(bucket);
  }

  /// The operation-name part of a [computeRequestKey] (`name:hash:vars`).
  static String _operationNameOf(String key) {
    final colon = key.indexOf(':');
    return colon < 0 ? key : key.substring(0, colon);
  }

  Map<String, dynamic>? _getRecord(String key) {
    // The overwhelmingly common case — no optimistic response in flight —
    // skips the merge entirely; this runs once per ref per record on every
    // denormalizing read.
    var record = _store.get(key);
    if (_optimisticLayers.isEmpty) return record;
    // Oldest to newest, so the latest optimistic value of a field wins and
    // fields a layer doesn't mention still come from the record beneath it.
    for (final layer in _optimisticLayers.values) {
      final overlay = layer.get(key);
      if (overlay != null)
        record = RecordSource.merge(record ?? const {}, overlay);
    }
    return record;
  }

  /// Normalizes [json], writing every nested entity it finds into [target]
  /// ([_store] unless given — an optimistic write passes its own layer, so
  /// removing the layer undoes all of it).
  ///
  /// When [typenames] is supplied, every `__typename` this walk encounters
  /// — at this map and every map nested under it, whether or not that
  /// nested map ends up replaced by a [RecordSource] ref — is added to it.
  /// This lets [writeQuery] collect a write's touched typenames in the same
  /// pass that builds the normalized record, instead of denormalizing the
  /// result afterwards purely to re-walk it for __typename.
  ///
  /// When [changed] is supplied, the key of every entity record this walk
  /// actually altered is added to it.
  ///
  /// [selection] is what the document asks of [json], null if unknown. A null
  /// it doesn't ask for isn't stored: generated models write every field of
  /// their type, and it would replace a value another query cached.
  Map<String, dynamic> _normalize(
    Map<String, dynamic> json,
    Selection? selection, [
    Set<String>? typenames,
    Set<String>? changed,
    RecordSource? target,
  ]) {
    final store = target ?? _store;
    final result = <String, dynamic>{};

    json.forEach((key, value) {
      // Scalars, most of a response, need no lookup.
      if (value is String || value is num || value is bool) {
        result[key] = value;
        return;
      }
      final field = selection?.field(key, json['__typename']);
      if (value == null &&
          selection != null &&
          field == null &&
          key != '__typename') {
        return;
      }
      result[key] = _normalizeValue(
        value,
        field?.selection,
        typenames,
        changed,
        target,
      );
    });

    final t = result['__typename'];
    if (t is String) typenames?.add(t);

    final entityKey = _keyGetter(json);
    if (entityKey != null) {
      final before = store.get(entityKey);
      store.set(entityKey, result);
      if (changed != null &&
          !_deepEquals.equals(before, store.get(entityKey))) {
        changed.add(entityKey);
      }
      return RecordSource.makeRef(entityKey);
    }

    return result;
  }

  dynamic _normalizeValue(
    dynamic value,
    Selection? selection, [
    Set<String>? typenames,
    Set<String>? changed,
    RecordSource? target,
  ]) {
    if (value is Map<String, dynamic>) {
      final entityKey = _keyGetter(value);
      final normalizedMap = _normalize(
        value,
        selection,
        typenames,
        changed,
        target,
      );
      if (entityKey != null) {
        return RecordSource.makeRef(entityKey);
      }
      return normalizedMap;
    } else if (value is List) {
      return value
          .map((v) => _normalizeValue(v, selection, typenames, changed, target))
          .toList();
    } else if (value != null &&
        value is! String &&
        value is! num &&
        value is! bool) {
      // A nested typed object (e.g. a generated freezed model field) that
      // the parent's own toJson() didn't already recursively convert —
      // json_serializable only does this when a class opts into
      // `explicitToJson: true`, which the generator's classes don't (it
      // breaks fromJson for classes with required fields; see
      // dart_codegen.dart). Coerce it into a plain JSON map ourselves so
      // normalize/denormalize always operates on JSON-safe data, whatever
      // the field's own toJson() behavior is.
      final asJson = _dataToJson(value);
      if (asJson is Map<String, dynamic>) {
        return _normalizeValue(asJson, selection, typenames, changed, target);
      }
    }
    return value;
  }

  /// Like [_denormalize], but only what [selection] asks for, so entities that
  /// refer back to each other end where the document does.
  dynamic _readSelected(dynamic value, Selection? selection, Set<String> deps) {
    if (selection == null) return _denormalize(value, deps);
    if (RecordSource.isRef(value)) {
      final id = RecordSource.getRefId(value);
      deps.add(id);
      final record = _getRecord(id);
      return record == null ? null : _readSelected(record, selection, deps);
    } else if (value is List) {
      return value.map((v) => _readSelected(v, selection, deps)).toList();
    } else if (value is! Map) {
      return value;
    }

    final typename = value['__typename'];
    final map = <String, dynamic>{
      if (value.containsKey('__typename')) '__typename': typename,
    };
    for (final MapEntry(:key, value: field) in selection.fields.entries) {
      // Generated schema operations select a clashing field as
      // `name__Org: name`, and their models write it back as `name`. The
      // alias is this type's selection, so it wins over a plain `name`.
      final name = field.name;
      final aliased = key != name && key == '${name}__$typename';
      if (aliased && value.containsKey(name)) {
        map[name] = _readSelected(value[name], field.selection, deps);
      }
      if (value.containsKey(key) && (aliased || !map.containsKey(key))) {
        map[key] = _readSelected(value[key], field.selection, deps);
      }
    }
    return map;
  }

  /// Resolves refs in [value] into plain JSON. When [deps] is supplied, the
  /// id of every ref followed is added to it (see [_queryDeps]).
  ///
  /// Records don't remember which fields a query selected, so entities that
  /// refer back to each other would expand forever. [path] holds the refs
  /// being expanded; meeting one again throws [_CircularDataException], which
  /// callers treat as a miss.
  /// Only [readFragment], composite requests, data that doesn't match its
  /// document and fields without sub-fields still come here.
  dynamic _denormalize(dynamic value, [Set<String>? deps, Set<String>? path]) {
    if (RecordSource.isRef(value)) {
      final id = RecordSource.getRefId(value);
      deps?.add(id);
      final refRecord = _getRecord(id);
      if (refRecord == null) return null;
      final expanding = path ?? <String>{};
      if (!expanding.add(id)) throw const _CircularDataException();
      final resolved = _denormalize(refRecord, deps, expanding);
      expanding.remove(id);
      return resolved;
    } else if (value is Map) {
      // Any [Map], not just Map<String, dynamic>: Hive returns nested maps
      // as Map<dynamic, dynamic>.
      final expanding = path ?? <String>{};
      final map = <String, dynamic>{};
      value.forEach((k, v) {
        map[k as String] = _denormalize(v, deps, expanding);
      });
      return map;
    } else if (value is List) {
      final expanding = path ?? <String>{};
      return value.map((v) => _denormalize(v, deps, expanding)).toList();
    }
    return value;
  }

  dynamic _dataToJson(dynamic data) {
    if (data == null) return null;
    try {
      return (data as dynamic).toJson();
    } catch (_) {
      return data;
    }
  }

  /// Every `__typename` reachable from the normalized [record], visiting each
  /// referenced entity once.
  Set<String> _collectTypenames(dynamic record) {
    final result = <String>{};
    final visited = <String>{};
    void walk(dynamic value) {
      if (RecordSource.isRef(value)) {
        final id = RecordSource.getRefId(value);
        if (visited.add(id)) walk(_store.get(id));
      } else if (value is Map) {
        final t = value['__typename'];
        if (t is String) result.add(t);
        value.values.forEach(walk);
      } else if (value is List) {
        value.forEach(walk);
      }
    }

    walk(record);
    return result;
  }

  void _notifyWatchers(GraphQLRequest request) {
    final key = computeRequestKey(request);
    final controllers = _watchers[key];
    if (controllers != null && controllers.isNotEmpty) {
      final data = readQuery(request);
      for (final controller in controllers) {
        controller.add(data);
      }
    }
  }

  /// Dumps the entire normalized record store — never includes optimistic
  /// layers. Used only by [HiveCache] to mirror state to disk.
  Map<String, Map<String, dynamic>> exportAll() => _store.toMap();

  /// Bulk-loads [records] into the store. Used only by [HiveCache.open] to
  /// hydrate a fresh [InMemoryCache] from a previously persisted box, before
  /// any reads/writes happen.
  ///
  /// Every seeded `ROOT_QUERY:` record also gets its `writtenAt` and
  /// typename bookkeeping populated, so a hydrated query is immediately
  /// visible to [writtenAt] and [matchingQueryKeys] (and therefore to
  /// `GraphQLClient.invalidateQueries`, by operation name *and* by type)
  /// without waiting for a live network response to re-write it. Hydrated
  /// data is timestamped as [DateTime.fromMillisecondsSinceEpoch]`(0)` —
  /// arbitrarily old, not "just written" — so it stays correctly stale under
  /// *any* configured `staleTime`, not just the default `Duration.zero`: a
  /// disk-persisted `HiveCache` value must never be treated as fresher than
  /// it can actually know it is, since the write that produced it may be
  /// long gone (a previous app run, possibly days ago).
  ///
  /// [retained] is a previous [exportRetained]. Without it there is no telling
  /// which records came from [writeFragment], so every record no query
  /// references is kept.
  void seed(
    Map<String, Map<String, dynamic>> records, {
    Map<String, int>? writtenAt,
    Iterable<String>? retained,
  }) {
    for (final entry in records.entries) {
      _store.set(entry.key, entry.value);
    }
    // Second pass: refs inside one root query may point at entity records
    // that appear later in [records], so typenames can only be collected
    // once the whole store is populated.
    const rootPrefix = 'ROOT_QUERY:';
    final arbitrarilyOld = DateTime.fromMillisecondsSinceEpoch(0);
    for (final entry in records.entries) {
      if (!entry.key.startsWith(rootPrefix)) continue;
      final requestKey = entry.key.substring(rootPrefix.length);
      final persisted = writtenAt?[requestKey];
      _trackQuery(
        requestKey,
        persisted == null
            ? arbitrarilyOld
            : DateTime.fromMillisecondsSinceEpoch(persisted),
        _collectTypenames(entry.value),
      );
    }
    if (retained != null) {
      _retained.addAll(retained);
    } else {
      final reachable = _reachableRecords();
      _retained.addAll(records.keys.where((k) => !reachable.contains(k)));
    }
    _version++;
  }

  /// Ids stored with [writeFragment] — for [HiveCache] to persist alongside
  /// [exportAll].
  Set<String> exportRetained() => Set.of(_retained);

  /// When each query was written, as milliseconds since the epoch — for
  /// [HiveCache] to persist alongside [exportAll].
  Map<String, int> exportWrittenAt() => {
    for (final e in _writtenAt.entries) e.key: e.value.millisecondsSinceEpoch,
  };
}

/// Thrown by [InMemoryCache._denormalize] for entities that contain themselves.
class _CircularDataException implements Exception {
  const _CircularDataException();
}

/// A [InMemoryCache._readCache] entry: [data] as of [version] — see that
/// field's doc comment for the invalidation scheme this is part of.
class _ReadCacheEntry {
  const _ReadCacheEntry(this.version, this.data, this.json);
  final int version;
  final dynamic data;

  /// The denormalized JSON [data] was parsed from — compared to decide
  /// whether a re-read actually changed what a watcher sees.
  final dynamic json;
}
