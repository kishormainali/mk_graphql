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
  static final RegExp _separators = RegExp(r'[-_ ]');

  static String _norm(String s) => s.toLowerCase().replaceAll(_separators, '');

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
      out[key] = (val != null && (w.sensitive[key] ??= _sensitiveKey(key)))
          ? mask
          : _copy(val, depth + 1, w);
    }
    return out;
  }

  /// Placeholder returned by [text] if scrubbing fails.
  static const String textUnavailable = '<error text unavailable>';

  /// Marker appended by [text] when the output was truncated.
  static const String truncationMarker = '...[truncated]';

  static bool _isIdent(int c) =>
      (c >= 0x30 && c <= 0x39) ||
      (c >= 0x41 && c <= 0x5a) ||
      (c >= 0x61 && c <= 0x7a) ||
      c == 0x5f ||
      c == 0x2d ||
      c == 0x2e;

  static bool _isJwtChar(int c) =>
      (c >= 0x30 && c <= 0x39) ||
      (c >= 0x41 && c <= 0x5a) ||
      (c >= 0x61 && c <= 0x7a) ||
      c == 0x5f ||
      c == 0x2d;

  static bool _isWs(int c) =>
      c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d || c == 0x0c;

  static bool _isQuote(int c) => c == 0x22 || c == 0x27;

  /// Scrubs free-form text (exception messages, error strings) of secrets
  /// and truncates it to [maxLength] (default 1000). A null [maxLength]
  /// disables truncation entirely (scrubbing only); note scrubbing can
  /// lengthen text, since masks may be longer than the values they replace.
  ///
  /// Masks `Bearer`/`Basic` credentials, `key=value` / `key: value` / quoted
  /// JSON-style pairs whose key matches [keyFragments] (or is one of
  /// [headerNames], masked to the end of the line), URL userinfo and the
  /// values of sensitive URL query parameters, and JWT-looking tokens.
  /// Truncation happens after scrubbing, so a secret never partially
  /// survives a cut. Runs in linear time and never throws; on failure it
  /// returns [textUnavailable].
  String text(String input, {int? maxLength = 1000}) {
    try {
      final scrubbed = _scrubText(input);
      if (maxLength == null || scrubbed.length <= maxLength) return scrubbed;
      var cut = maxLength < 0 ? 0 : maxLength;
      if (cut > 0 && (scrubbed.codeUnitAt(cut - 1) & 0xfc00) == 0xd800) {
        cut--;
      }
      return scrubbed.substring(0, cut) + truncationMarker;
    } catch (_) {
      return textUnavailable;
    }
  }

  String _scrubText(String s) {
    final n = s.length;
    final out = StringBuffer();
    final frags = keyFragments.map(_norm).where((f) => f.isNotEmpty).toList();
    final names = headerNames.map(_norm).toSet();
    var i = 0;
    while (i < n) {
      final c = s.codeUnitAt(i);
      // URL authority: strip userinfo.
      if (c == 0x3a && s.startsWith('//', i + 1)) {
        out.write('://');
        var a = i + 3;
        var at = -1;
        while (a < n) {
          final ch = s.codeUnitAt(a);
          if (ch == 0x2f ||
              ch == 0x3f ||
              ch == 0x23 ||
              _isWs(ch) ||
              _isQuote(ch)) {
            break;
          }
          if (ch == 0x40) at = a;
          a++;
        }
        out.write(s.substring(at < 0 ? i + 3 : at + 1, a));
        i = a;
        continue;
      }
      if (!_isIdent(c)) {
        out.writeCharCode(c);
        i++;
        continue;
      }
      var j = i;
      while (j < n && _isIdent(s.codeUnitAt(j))) {
        j++;
      }
      // JWT.
      if (s.startsWith('eyJ', i)) {
        var p = i + 3;
        final s1 = p;
        while (p < n && _isJwtChar(s.codeUnitAt(p))) {
          p++;
        }
        if (p > s1 && p < n && s.codeUnitAt(p) == 0x2e) {
          p++;
          final s2 = p;
          while (p < n && _isJwtChar(s.codeUnitAt(p))) {
            p++;
          }
          if (p > s2 && p < n && s.codeUnitAt(p) == 0x2e) {
            p++;
            while (p < n && _isJwtChar(s.codeUnitAt(p))) {
              p++;
            }
            out.write(mask);
            i = p;
            continue;
          }
        }
      }
      final word = s.substring(i, j);
      final lower = word.toLowerCase();
      // Bearer / Basic credentials.
      if (lower == 'bearer' || lower == 'basic') {
        var k = j;
        while (k < n && _isWs(s.codeUnitAt(k))) {
          k++;
        }
        var e = k;
        while (e < n && !_isWs(s.codeUnitAt(e))) {
          e++;
        }
        if (k > j && e > k) {
          out
            ..write(word)
            ..write(s.substring(j, k))
            ..write(mask);
          i = e;
          continue;
        }
      }
      // key <sep> value pairs.
      var k = j;
      while (k < n && s.codeUnitAt(k) == 0x5c) {
        k++;
      }
      if (k < n && _isQuote(s.codeUnitAt(k))) k++;
      while (k < n && (s.codeUnitAt(k) == 0x20 || s.codeUnitAt(k) == 0x09)) {
        k++;
      }
      final isSep =
          k < n &&
          (s.codeUnitAt(k) == 0x3d ||
              (s.codeUnitAt(k) == 0x3a && !s.startsWith('//', k + 1)));
      if (isSep) {
        final norm = _norm(word);
        final isName = names.contains(norm);
        final sensitive = isName || frags.any(norm.contains);
        if (sensitive) {
          out.write(s.substring(i, k + 1));
          var v = k + 1;
          while (v < n &&
              (s.codeUnitAt(v) == 0x20 || s.codeUnitAt(v) == 0x09)) {
            out.writeCharCode(s.codeUnitAt(v));
            v++;
          }
          i = _maskValue(s, v, out, toLineEnd: isName);
          continue;
        }
      }
      out.write(word);
      i = j;
    }
    return out.toString();
  }

  // Writes the masked form of the value starting at [v]; returns the index
  // after it.
  int _maskValue(String s, int v, StringBuffer out, {required bool toLineEnd}) {
    final n = s.length;
    if (v >= n) {
      out.write(mask);
      return n;
    }
    var q = v;
    var escaped = false;
    if (s.codeUnitAt(q) == 0x5c && q + 1 < n && _isQuote(s.codeUnitAt(q + 1))) {
      escaped = true;
      q++;
    }
    final c = s.codeUnitAt(q);
    if (_isQuote(c)) {
      final close = _closingQuote(s, q + 1, c, skipEscapes: !escaped);
      final end = close < 0 ? n : close;
      final bs = escaped ? String.fromCharCode(0x5c) : '';
      out
        ..write(bs)
        ..writeCharCode(c)
        ..write(mask);
      if (close < 0) return n;
      // Drop a trailing backslash of an escaped closing quote.
      out
        ..write(bs)
        ..writeCharCode(c);
      return end + 1;
    }
    var e = v;
    if (toLineEnd) {
      while (e < n && s.codeUnitAt(e) != 0x0a && s.codeUnitAt(e) != 0x0d) {
        e++;
      }
    } else {
      final first = _firstToken(s, v);
      e = first;
      final w = s.substring(v, e).toLowerCase();
      if (w == 'bearer' || w == 'basic') {
        var k = e;
        while (k < n && _isWs(s.codeUnitAt(k))) {
          k++;
        }
        e = _firstToken(s, k);
      }
    }
    out.write(mask);
    return e;
  }

  // Index of the quote [quote] closing a value that starts at [from], or -1.
  // With [skipEscapes], a backslash escapes the next character (so `\"` does
  // not close the value); a trailing lone backslash just ends the scan.
  // Single pass, linear time.
  static int _closingQuote(
    String s,
    int from,
    int quote, {
    required bool skipEscapes,
  }) {
    if (!skipEscapes) return s.indexOf(String.fromCharCode(quote), from);
    final n = s.length;
    var i = from;
    while (i < n) {
      final ch = s.codeUnitAt(i);
      if (ch == 0x5c) {
        i += 2;
        continue;
      }
      if (ch == quote) return i;
      i++;
    }
    return -1;
  }

  static int _firstToken(String s, int from) {
    var e = from;
    while (e < s.length) {
      final ch = s.codeUnitAt(e);
      if (_isWs(ch) || ch == 0x26 || ch == 0x2c || ch == 0x3b || _isQuote(ch)) {
        break;
      }
      e++;
    }
    return e;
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

  /// Verdict per key: responses repeat the same few keys on every item.
  final Map<String, bool> sensitive = {};
}
