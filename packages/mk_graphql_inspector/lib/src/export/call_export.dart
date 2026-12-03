import 'dart:convert';

import 'package:flutter/foundation.dart' show internal;

import '../model/inspected_call.dart';
import '../redaction/inspector_redaction.dart';

// RFC 9110 token characters.
final RegExp _headerToken = RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$");

/// Wraps [s] in POSIX single quotes, turning each inner `'` into `'\''`.
String _sh(String s) => "'${s.replaceAll("'", r"'\''")}'";

Object? _safe(Object? v, [List<Object> path = const <Object>[]]) {
  if (v == null || v is String || v is bool || v is int) return v;
  if (v is double) return v.isFinite ? v : v.toString();
  if (v is Map || v is Iterable) {
    // `path` holds only the current ancestors, so shared (non-cyclic)
    // subtrees are fine while a self-reference is cut immediately.
    if (path.length > 50) return '<max depth>';
    if (path.any((a) => identical(a, v))) return '<cycle>';
    final next = [...path, v];
    if (v is Map) {
      return {for (final e in v.entries) '${e.key}': _safe(e.value, next)};
    }
    return [for (final e in v as Iterable) _safe(e, next)];
  }
  return v.toString();
}

// Control characters (CR, LF, NUL, DEL, ...) would corrupt a shell command.
final RegExp _control = RegExp(r'[\x00-\x1f\x7f]');

String _encode(Object? v, {String? indent}) {
  Object? toEncodable(Object? o) => o.toString();
  return JsonEncoder.withIndent(indent, toEncodable).convert(_safe(v));
}

/// Pretty-prints [v] as 2-space JSON. Never throws. For the inspector UI.
@internal
String prettyJson(Object? v) => _encode(v, indent: '  ');

/// Formats [call] as a `curl` command.
///
/// Always uses POST: the original transport verb (e.g. GET for queries) is not
/// preserved. Sensitive query parameters in [endpoint] are masked, so the
/// command may need the real credential substituted before it is run.
/// Control characters in header values are replaced by spaces.
///
/// Pure formatting: [call] is assumed to be already redacted at capture time.
/// The caller-supplied [endpoint] may carry secrets, so it is scrubbed with
/// [redaction] first. Every value is POSIX single-quote escaped; header names
/// outside the HTTP token set are skipped. `Content-Type: application/json`
/// is added when no such header (any case) is recorded. The body holds
/// `query`, plus `variables` only when non-empty and `operationName` only
/// when non-empty.
String toCurl(
  InspectedCall call, {
  required String endpoint,
  InspectorRedaction redaction = const InspectorRedaction(),
}) {
  final args = <String>[
    "curl -X POST ${_sh(
      // No truncation: a cut URL would silently yield a wrong cURL, and
      // scrubbing can lengthen text (e.g. `token=` becomes `token=***`).
      redaction.text(endpoint, maxLength: null),
    )}",
  ];
  var hasContentType = false;
  call.requestHeaders.forEach((name, value) {
    if (!_headerToken.hasMatch(name)) return;
    if (name.toLowerCase() == 'content-type') hasContentType = true;
    args.add('-H ${_sh('$name: ${value.replaceAll(_control, ' ')}')}');
  });
  if (!hasContentType) args.add("-H 'Content-Type: application/json'");
  final body = <String, Object?>{
    'query': call.document,
    if (call.variables.isNotEmpty) 'variables': call.variables,
    if (call.operationName.isNotEmpty) 'operationName': call.operationName,
  };
  args.add('--data-raw ${_sh(_encode(body))}');
  return args.join(' \\\n  ');
}

/// Formats [call] as pretty-printed (2-space) JSON.
///
/// Null fields are kept for a stable shape. Never throws: unknown objects are
/// stringified, non-finite doubles become strings and over-deep or cyclic
/// structures are cut off.
String toJson(InspectedCall call) => _encode({
  'id': call.id,
  'operationName': call.operationName,
  'operationType': call.operationType.name,
  'status': call.status.name,
  'startedAt': call.startedAt.toUtc().toIso8601String(),
  'durationMs': call.duration?.inMilliseconds,
  'httpStatus': call.httpStatus,
  'document': call.document,
  'variables': call.variables,
  'requestHeaders': call.requestHeaders,
  'responseData': call.responseData,
  'errors': call.errors,
  'transportError': call.transportError,
  'screen': call.screen,
  'events': [
    for (final e in call.events)
      {
        'at': e.at.toUtc().toIso8601String(),
        'data': e.data,
        'errors': e.errors,
      },
  ],
}, indent: '  ');
