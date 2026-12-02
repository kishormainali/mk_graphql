import 'dart:collection';
import 'dart:typed_data';

/// Capture-time redaction for the traffic inspector.
///
/// Every method returns a fresh copy; inputs (which may also be sent over the
/// wire) are never mutated.
class InspectorRedaction {
  /// Creates a redaction policy.
  const InspectorRedaction({
    this.headerNames = defaultHeaderNames,
    this.keyFragments = defaultKeyFragments,
    this.mask = '***',
  });

  /// Header names masked by default (matched case-insensitively).
  static const Set<String> defaultHeaderNames = {
    'authorization',
    'cookie',
    'set-cookie',
  };

  /// Key fragments masked by default (matched case-insensitively).
  static const Set<String> defaultKeyFragments = {
    'password',
    'token',
    'secret',
    'authorization',
    'apikey',
    'api_key',
    'api-key',
    'api key',
  };

  /// Maximum nesting depth copied by [json]; deeper values are replaced.
  static const int maxDepth = 20;

  /// Header names whose values are masked (case-insensitive).
  final Set<String> headerNames;

  /// Key fragments; a key containing any of them has its value masked.
  final Set<String> keyFragments;

  /// Replacement for masked values.
  final String mask;

  // Lowercases and strips `-`, `_` and spaces so `X-Api-Key`, `x_api_key`
  // and `apikey` compare equal.
  static String _norm(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[-_ ]'), '');

  bool _sensitiveKey(String key) {
    final k = _norm(key);
    for (final f in keyFragments) {
      final nf = _norm(f);
      if (nf.isNotEmpty && k.contains(nf)) return true;
    }
    return false;
  }

  /// Returns a copy of [h] with sensitive header values masked.
  ///
  /// A header is masked if its name is in [headerNames] or contains a key
  /// fragment (so `Proxy-Authorization`, `X-Auth-Token`, `X-Api-Key` match).
  Map<String, String> headers(Map<String, String> h) {
    final names = headerNames.map(_norm).toSet();
    return {
      for (final e in h.entries)
        e.key: (names.contains(_norm(e.key)) || _sensitiveKey(e.key))
            ? mask
            : e.value,
    };
  }

  static const String _sizeLimit = '<size limit exceeded>';

  /// Maximum number of values visited by one [json] call.
  static const int maxNodes = 50000;

  /// Returns a deep, JSON-safe copy of [value] with secret values masked.
  ///
  /// Values whose key contains a fragment are masked (null stays null).
  /// Any [Iterable] becomes a list and a [MapEntry] a one-key map. Cycles,
  /// excess depth and excess size become placeholder strings. Non-finite
  /// doubles become strings. Other arbitrary objects are stringified with
  /// `toString()` verbatim (secrets inside their text are NOT masked).
  /// Never throws.
  Object? json(Object? value) => _copy(value, 0, _Walk());

  Object? _copy(Object? v, int depth, _Walk w) {
    if (++w.nodes > maxNodes) return _sizeLimit;
    if (v == null) return v;
    if (v is bool || v is String) return v;
    if (v is num) return v is double && !v.isFinite ? v.toString() : v;
    if (depth >= maxDepth) return '<max depth exceeded>';
    try {
      if (v is TypedData) {
        return '<${v.runtimeType} ${v.lengthInBytes} bytes>';
      }
      if (v is Map || v is Iterable || v is MapEntry) {
        if (!w.path.add(v)) return '<cycle>';
        try {
          if (v is Map) {
            return _copyPairs(v.entries, depth, w);
          }
          if (v is MapEntry) return _copyPairs([v], depth, w);
          final list = <Object?>[];
          final it = (v as Iterable).iterator;
          while (true) {
            if (w.nodes > maxNodes) {
              list.add(_sizeLimit);
              break;
            }
            if (!it.moveNext()) break;
            list.add(_copy(it.current, depth + 1, w));
          }
          return list;
        } finally {
          w.path.remove(v);
        }
      }
      return v.toString();
    } catch (_) {
      return '<unprintable ${v.runtimeType}>';
    }
  }

  Map<String, Object?> _copyPairs(
    Iterable<MapEntry<Object?, Object?>> entries,
    int depth,
    _Walk w,
  ) {
    final out = <String, Object?>{};
    final it = entries.iterator;
    while (true) {
      if (w.nodes > maxNodes) {
        out['<truncated>'] = _sizeLimit;
        break;
      }
      if (!it.moveNext()) break;
      final e = it.current;
      final key = e.key.toString();
      final val = e.value;
      out[key] = (val != null && _sensitiveKey(key))
          ? mask
          : _copy(val, depth + 1, w);
    }
    return out;
  }

  /// Returns [source] with literal values of sensitive arguments, object
  /// fields and variable defaults (e.g. `password: "hunter2"`,
  /// `$token: String = "x"`) replaced by the mask.
  ///
  /// Variable references are left alone. Works token-wise, so it also
  /// handles invalid documents; returns [source] unchanged if nothing needed
  /// masking. The scanner is bounds-checked and cannot throw. Known
  /// limitation: enum-literal values are not masked.
  String document(String source) => _maskDocument(source);

  static bool _isNameStart(int c) =>
      c == 0x5F || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A);
  static bool _isDigit(int c) => c >= 0x30 && c <= 0x39;
  static bool _isSpace(int c) =>
      c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x2C;

  // Index just past the string literal starting at [i] (unterminated -> end).
  static int _skipString(String s, int i) {
    if (s.startsWith('"""', i)) {
      var j = i + 3;
      while (j < s.length) {
        if (s.startsWith(r'\"""', j)) {
          j += 4;
        } else if (s.startsWith('"""', j)) {
          return j + 3;
        } else {
          j++;
        }
      }
      return s.length;
    }
    var j = i + 1;
    while (j < s.length) {
      final c = s.codeUnitAt(j);
      if (c == 0x5C) {
        j += 2;
      } else if (c == 0x22) {
        return j + 1;
      } else if (c == 0x0A) {
        return j;
      } else {
        j++;
      }
    }
    return s.length;
  }

  // Index just past the balanced [ ] / { } group starting at [i].
  static int _skipGroup(String s, int i) {
    var depth = 0;
    var j = i;
    while (j < s.length) {
      final c = s.codeUnitAt(j);
      if (c == 0x22) {
        j = _skipString(s, j);
        continue;
      }
      if (c == 0x23) {
        final nl = s.indexOf('\n', j);
        j = nl < 0 ? s.length : nl;
        continue;
      }
      if (c == 0x5B || c == 0x7B) depth++;
      if (c == 0x5D || c == 0x7D) {
        depth--;
        if (depth <= 0) return j + 1;
      }
      j++;
    }
    return s.length;
  }

  // Skips whitespace, commas and `#` comments.
  static int _skipWs(String s, int i) {
    while (i < s.length) {
      final c = s.codeUnitAt(i);
      if (_isSpace(c)) {
        i++;
      } else if (c == 0x23) {
        final nl = s.indexOf('\n', i);
        i = nl < 0 ? s.length : nl;
      } else {
        break;
      }
    }
    return i;
  }

  // End of a maskable literal (string, number, list, object) at [v], or null.
  static int? _literalEnd(String s, int v) {
    if (v >= s.length) return null;
    final vc = s.codeUnitAt(v);
    if (vc == 0x22) return _skipString(s, v);
    if (vc == 0x2D || _isDigit(vc)) {
      var end = v;
      while (end < s.length &&
          !_isSpace(s.codeUnitAt(end)) &&
          !')]}#'.contains(s[end])) {
        end++;
      }
      return end;
    }
    if (vc == 0x5B || vc == 0x7B) return _skipGroup(s, v);
    return null;
  }

  static int _nameEnd(String s, int i) {
    var j = i;
    while (j < s.length &&
        (_isNameStart(s.codeUnitAt(j)) || _isDigit(s.codeUnitAt(j)))) {
      j++;
    }
    return j;
  }

  String _maskDocument(String s) {
    final lit =
        '"${mask.replaceAll(r'\', r'\\').replaceAll('"', r'\"').replaceAll('\n', r'\n').replaceAll('\r', r'\r')}"';
    final out = StringBuffer();
    var i = 0;
    var changed = false;
    while (i < s.length) {
      final c = s.codeUnitAt(i);
      if (c == 0x23) {
        final nl = s.indexOf('\n', i);
        final end = nl < 0 ? s.length : nl;
        out.write(s.substring(i, end));
        i = end;
      } else if (c == 0x22) {
        final end = _skipString(s, i);
        out.write(s.substring(i, end));
        i = end;
      } else if (c == 0x24) {
        // Variable: `$name[: Type][= default]`; mask the default if sensitive.
        final j = _nameEnd(s, i + 1);
        final sensitive = _sensitiveKey(s.substring(i + 1, j));
        out.write(s.substring(i, j));
        i = j;
        if (!sensitive) continue;
        var k = _skipWs(s, i);
        if (k >= s.length || s.codeUnitAt(k) != 0x3A) continue;
        k = _skipWs(s, k + 1);
        // Skip the type: names, `[`, `]`, `!`.
        while (k < s.length) {
          final tc = s.codeUnitAt(k);
          if (_isNameStart(tc) ||
              _isDigit(tc) ||
              tc == 0x5B ||
              tc == 0x5D ||
              tc == 0x21) {
            k++;
          } else {
            final n = _skipWs(s, k);
            if (n == k) break;
            k = n;
          }
        }
        if (k >= s.length || s.codeUnitAt(k) != 0x3D) continue;
        final v = _skipWs(s, k + 1);
        final end = _literalEnd(s, v);
        if (end == null) continue;
        out
          ..write(s.substring(i, v))
          ..write(lit);
        i = end;
        changed = true;
      } else if (_isNameStart(c)) {
        final j = _nameEnd(s, i);
        final name = s.substring(i, j);
        out.write(name);
        i = j;
        if (!_sensitiveKey(name)) continue;
        final k = _skipWs(s, i);
        if (k >= s.length || s.codeUnitAt(k) != 0x3A) continue;
        final v = _skipWs(s, k + 1);
        final end = _literalEnd(s, v);
        if (end == null) continue;
        out
          ..write(s.substring(i, v))
          ..write(lit);
        i = end;
        changed = true;
      } else {
        out.writeCharCode(c);
        i++;
      }
    }
    return changed ? out.toString() : s;
  }
}

class _Walk {
  int nodes = 0;
  final Set<Object> path = HashSet<Object>.identity();
}
