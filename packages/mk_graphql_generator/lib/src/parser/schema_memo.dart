import 'dart:collection';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'graphql_parser.dart';

/// Memoizes work that depends only on the schema's text.
///
/// A build handles many feature files against one schema, and the builder
/// hands each its own freshly read copy of that text — so without this every
/// file re-parses and re-hashes the whole schema, a cost that grows with the
/// schema while the file being generated stays small.
///
/// Keyed by content (not identity) since each file's copy is a distinct
/// [String]; a small LRU bound covers a monorepo building a few schemas.
/// [ParsedGraphQLDocument]s are never mutated after parsing, so sharing one
/// across files is safe.
class SchemaMemo {
  SchemaMemo._();

  static const _maxEntries = 4;

  static final _parsed = LinkedHashMap<String, ParsedGraphQLDocument>();
  static final _digests = LinkedHashMap<String, String>();

  /// How many times [parse] actually parsed (rather than hit the memo);
  /// for tests.
  static int parseCount = 0;

  /// [ParsedGraphQLDocument.parse] of [schema], computed once per distinct
  /// content. A schema that fails to parse is not memoized — it throws on
  /// every call.
  static ParsedGraphQLDocument parse(String schema) {
    final hit = _parsed.remove(schema);
    if (hit != null) {
      _parsed[schema] = hit;
      return hit;
    }
    parseCount++;
    final parsed = ParsedGraphQLDocument.parse(schema);
    _parsed[schema] = parsed;
    if (_parsed.length > _maxEntries) _parsed.remove(_parsed.keys.first);
    return parsed;
  }

  /// SHA-256 of [schema], computed once per distinct content — what
  /// `GeneratorCache` keys feature files on instead of the schema text.
  static String digest(String schema) {
    final hit = _digests.remove(schema);
    if (hit != null) {
      _digests[schema] = hit;
      return hit;
    }
    final digest = sha256.convert(utf8.encode(schema)).toString();
    _digests[schema] = digest;
    if (_digests.length > _maxEntries) _digests.remove(_digests.keys.first);
    return digest;
  }

  /// Clears the memo and counter; for tests.
  static void reset() {
    _parsed.clear();
    _digests.clear();
    parseCount = 0;
  }
}
