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
  };

  /// Maximum nesting depth copied by [json]; deeper values are replaced.
  static const int maxDepth = 20;

  /// Header names whose values are masked (case-insensitive).
  final Set<String> headerNames;

  /// Key fragments; a key containing any of them has its value masked.
  final Set<String> keyFragments;

  /// Replacement for masked values.
  final String mask;

  bool _sensitiveKey(String key) {
    final k = key.toLowerCase();
    for (final f in keyFragments) {
      if (f.isNotEmpty && k.contains(f.toLowerCase())) return true;
    }
    return false;
  }

  /// Returns a copy of [h] with sensitive header values masked.
  Map<String, String> headers(Map<String, String> h) {
    final names = headerNames.map((e) => e.toLowerCase()).toSet();
    return {
      for (final e in h.entries)
        e.key: names.contains(e.key.toLowerCase()) ? mask : e.value,
    };
  }

  /// Returns a deep, JSON-safe copy of [value] with secret values masked.
  ///
  /// Values whose key contains a fragment are masked (null stays null).
  /// Non-JSON values become their `toString()`; this never throws.
  Object? json(Object? value) => _copy(value, 0);

  Object? _copy(Object? v, int depth) {
    if (v == null || v is num || v is bool || v is String) return v;
    if (depth >= maxDepth) return '<max depth exceeded>';
    try {
      if (v is Map) {
        final out = <String, Object?>{};
        for (final e in v.entries) {
          final key = e.key.toString();
          final val = e.value;
          out[key] = (val != null && _sensitiveKey(key))
              ? mask
              : _copy(val, depth + 1);
        }
        return out;
      }
      if (v is TypedData) {
        return '<${v.runtimeType} ${v.lengthInBytes} bytes>';
      }
      if (v is List) return [for (final x in v) _copy(x, depth + 1)];
      return v.toString();
    } catch (_) {
      return '<unprintable ${v.runtimeType}>';
    }
  }

  /// Returns [source] with literal values of sensitive arguments/object
  /// fields (e.g. `password: "hunter2"`) replaced by the mask.
  ///
  /// Variable references are left alone. Works token-wise, so it also
  /// handles invalid documents; returns [source] unchanged if nothing needed
  /// masking. Never throws.
  String document(String source) {
    try {
      return _maskDocument(source);
    } catch (_) {
      return '<document redacted>';
    }
  }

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
      if (c == 0x5B || c == 0x7B) depth++;
      if (c == 0x5D || c == 0x7D) {
        depth--;
        if (depth <= 0) return j + 1;
      }
      j++;
    }
    return s.length;
  }

  String _maskDocument(String s) {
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
        // Variable reference/definition: copy `$` plus its name untouched.
        var j = i + 1;
        while (j < s.length &&
            (_isNameStart(s.codeUnitAt(j)) || _isDigit(s.codeUnitAt(j)))) {
          j++;
        }
        out.write(s.substring(i, j));
        i = j;
      } else if (_isNameStart(c)) {
        var j = i + 1;
        while (j < s.length &&
            (_isNameStart(s.codeUnitAt(j)) || _isDigit(s.codeUnitAt(j)))) {
          j++;
        }
        final name = s.substring(i, j);
        out.write(name);
        i = j;
        if (!_sensitiveKey(name)) continue;
        var k = i;
        while (k < s.length && _isSpace(s.codeUnitAt(k)) && s[k] != ',') {
          k++;
        }
        if (k >= s.length || s.codeUnitAt(k) != 0x3A) continue;
        var v = k + 1;
        while (v < s.length && _isSpace(s.codeUnitAt(v))) {
          v++;
        }
        if (v >= s.length) continue;
        final vc = s.codeUnitAt(v);
        int? end;
        if (vc == 0x22) {
          end = _skipString(s, v);
        } else if (vc == 0x2D || _isDigit(vc)) {
          end = v;
          while (end! < s.length &&
              !_isSpace(s.codeUnitAt(end)) &&
              !')]}'.contains(s[end])) {
            end++;
          }
        } else if (vc == 0x5B || vc == 0x7B) {
          end = _skipGroup(s, v);
        }
        if (end == null) continue;
        out
          ..write(s.substring(i, v))
          ..write('"$mask"');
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
