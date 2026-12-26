/// Key-value storage map for normalized GraphQL entities and references.
class RecordSource {
  final Map<String, Map<String, dynamic>> _data = {};

  Map<String, dynamic>? get(String key) => _data[key];

  void set(String key, Map<String, dynamic> record) {
    if (_data.containsKey(key)) {
      _data[key] = merge(_data[key]!, record);
    } else {
      _data[key] = Map<String, dynamic>.from(record);
    }
  }

  /// [base] with [incoming]'s fields on top, as a new map.
  ///
  /// An embedded object (no id, so stored inline) is merged field by field
  /// when both sides have the same `__typename`: two queries may select
  /// different fields of it. Everything else is replaced, including maps
  /// without a `__typename`, which are JSON scalars.
  static Map<String, dynamic> merge(
    Map<String, dynamic> base,
    Map<String, dynamic> incoming,
  ) {
    final result = {...base, ...incoming};
    for (final MapEntry(:key, :value) in incoming.entries) {
      final old = base[key];
      if (value is Map &&
          old is Map &&
          value['__typename'] is String &&
          value['__typename'] == old['__typename']) {
        result[key] = merge(old.cast(), value.cast());
      }
    }
    return result;
  }

  void delete(String key) => _data.remove(key);

  void clear() => _data.clear();

  Map<String, Map<String, dynamic>> toMap() => Map.unmodifiable(_data);

  static bool isRef(dynamic value) =>
      value is Map && value.length == 1 && value.containsKey('__ref');

  static String getRefId(dynamic value) => value['__ref'] as String;

  static Map<String, String> makeRef(String id) => {'__ref': id};
}
