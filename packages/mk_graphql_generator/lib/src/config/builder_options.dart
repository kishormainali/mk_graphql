import 'dart:io';
import 'package:build/build.dart';
import 'package:path/path.dart' as p;

import '../validation/operation_validator.dart';

/// Configuration options passed to [MkGraphQLBuilder] from `build.yaml`.
class MkGraphQLConfig {
  /// Custom path to GraphQL schema SDL file (e.g. `lib/graphql/schema.graphql`).
  final String? schemaPath;

  /// Custom directory for shared generated artifacts (enums, inputs, models).
  /// If omitted, defaults to `generated/` within the schema file's directory.
  final String? sharedDir;

  /// Whether to cache generated artifacts to avoid re-generating. Defaults to `true`.
  final bool cache;

  /// Custom scalar type mappings from GraphQL scalar names to Dart types.
  final Map<String, String> scalars;

  /// What to do with operations that don't match the schema (unknown
  /// fields, arguments or types, a missing required argument, ...).
  /// Defaults to [ValidationMode.error]; needs a schema to check against.
  final ValidationMode validate;

  /// Whether generated freezed classes keep the `map`/`when` pattern
  /// methods. Defaults to `false`: they are a large share of the generated
  /// code, and `switch` covers them.
  final bool freezedPatterns;

  /// The `Query`/`Mutation`/`Subscription` fields to generate requests, client
  /// methods and `{Type}Model` classes for. Null means all of them; an empty
  /// set (the default) means none.
  final Set<String>? schemaOperations;

  /// Whether every schema type gets a `{Type}Model` class, even those no field
  /// in [schemaOperations] reaches. True by default and for
  /// `schema_operations: models`.
  final bool schemaModels;

  /// How many object levels deep a selection generated from the schema goes
  /// (schema requests, and operation fields written without a selection).
  /// Deeper fields are left out. Defaults to 6: the size of a selection grows
  /// with the number of paths through the type graph, which explodes past a
  /// few levels in a densely linked schema.
  final int maxSelectionDepth;

  const MkGraphQLConfig({
    this.schemaPath,
    this.sharedDir,
    this.cache = true,
    this.scalars = const {},
    this.validate = ValidationMode.error,
    this.freezedPatterns = false,
    this.schemaOperations = const {},
    this.schemaModels = true,
    this.maxSelectionDepth = defaultMaxSelectionDepth,
  });

  static const defaultMaxSelectionDepth = 6;

  /// [autoDetectedSchemaPath] lets a caller that already walked `lib/` for
  /// its own purposes (e.g. [MkGraphQLBuilder]'s factory, which scans it for
  /// every `.graphql`/`.gql` file anyway) hand over the schema file it found
  /// instead of this doing its own separate recursive [Directory.listSync]
  /// of the same tree — two full scans back-to-back in the same builder
  /// construction otherwise. Only consulted when `schema_path` isn't set in
  /// `build.yaml`; still falls back to [_findSchemaPath]'s own scan when
  /// omitted, so any other caller (tests included) keeps working unchanged.
  factory MkGraphQLConfig.fromOptions(
    BuilderOptions options, {
    String? autoDetectedSchemaPath,
  }) {
    final cfg = options.config;

    // 1. Schema path
    final rawSchemaPath = cfg['schema_path'] ?? cfg['schemaPath'];
    String? schemaPath;
    if (rawSchemaPath is String && rawSchemaPath.trim().isNotEmpty) {
      schemaPath = p.normalize(rawSchemaPath.trim());
    } else {
      schemaPath = autoDetectedSchemaPath ?? _findSchemaPath();
    }

    // 2. Shared directory
    final rawSharedDir = cfg['shared_dir'] ??
        cfg['sharedDir'] ??
        cfg['shared_path'] ??
        cfg['sharedPath'];
    String? sharedDir;
    if (rawSharedDir is String && rawSharedDir.trim().isNotEmpty) {
      sharedDir = p.normalize(rawSharedDir.trim());
    } else if (schemaPath != null) {
      sharedDir = p.normalize(p.join(p.dirname(schemaPath), 'generated'));
    }

    // 3. Cache flag (defaults to true)
    final cache = cfg['cache'] is bool ? cfg['cache'] as bool : true;

    // 4. Custom scalars mapping
    final rawScalars = cfg['scalars'];
    final scalars = <String, String>{};
    if (rawScalars is Map) {
      rawScalars.forEach((k, v) {
        if (k != null && v != null) scalars[k.toString()] = v.toString();
      });
    }

    // 5. Freezed pattern methods (defaults to off)
    final rawPatterns = cfg['freezed_patterns'] ?? cfg['freezedPatterns'];
    if (rawPatterns != null && rawPatterns is! bool) {
      throw ArgumentError.value(
        rawPatterns,
        'freezed_patterns',
        'mk_graphql_generator: `freezed_patterns` must be true or false',
      );
    }

    // 6. Depth of schema-generated selections
    final rawDepth = cfg['max_selection_depth'] ?? cfg['maxSelectionDepth'];
    if (rawDepth != null && (rawDepth is! int || rawDepth < 1)) {
      throw ArgumentError.value(
        rawDepth,
        'max_selection_depth',
        'mk_graphql_generator: `max_selection_depth` must be a positive integer',
      );
    }

    // 7. Schema-wide operations and models (defaults to models only)
    final rawOperations = cfg['schema_operations'] ??
        cfg['schemaOperations'] ??
        _schemaModelsOnly;
    final modelsOnly = rawOperations is String &&
        rawOperations.trim().toLowerCase() == _schemaModelsOnly;

    return MkGraphQLConfig(
      schemaPath: schemaPath,
      sharedDir: sharedDir,
      cache: cache,
      scalars: Map.unmodifiable(scalars),
      validate: _parseValidate(cfg['validate']),
      freezedPatterns: rawPatterns == true,
      schemaOperations:
          modelsOnly ? const {} : _parseSchemaOperations(rawOperations),
      schemaModels: modelsOnly,
      maxSelectionDepth: rawDepth as int? ?? defaultMaxSelectionDepth,
    );
  }

  /// `error` (default), `warn` or `off`; a boolean means error/off. Anything
  /// else throws — guessing would silently change whether the build fails.
  static ValidationMode _parseValidate(Object? raw) {
    if (raw == null) return ValidationMode.error;
    if (raw is bool) return raw ? ValidationMode.error : ValidationMode.off;
    final text = raw.toString().trim().toLowerCase();
    for (final mode in ValidationMode.values) {
      if (mode.name == text) return mode;
    }
    throw ArgumentError.value(
      raw,
      'validate',
      'mk_graphql_generator: `validate` must be one of '
          '${ValidationMode.values.map((m) => m.name).join(', ')}',
    );
  }

  static const _schemaModelsOnly = 'models';

  /// `all`, `none` or a list of root field names; a boolean means all/none.
  /// Returns null for all of them. Anything else throws.
  static Set<String>? _parseSchemaOperations(Object raw) {
    if (raw == false) return const {};
    if (raw == true) return null;
    if (raw is String) {
      final text = raw.trim().toLowerCase();
      if (text == 'all') return null;
      if (text == 'none') return const {};
    } else if (raw is List &&
        raw.every((field) => field is String && field.trim().isNotEmpty)) {
      return Set.unmodifiable(raw.map((field) => (field as String).trim()));
    }
    throw ArgumentError.value(
      raw,
      'schema_operations',
      'mk_graphql_generator: `schema_operations` must be models, all, none or '
          'a list of Query/Mutation/Subscription field names',
    );
  }

  static String? _findSchemaPath() {
    final libDir = Directory('lib');
    if (libDir.existsSync()) {
      final matches =
          libDir.listSync(recursive: true).whereType<File>().where((f) {
        final name = p.basename(f.path);
        return name == 'schema.graphql' || name == 'schema.gql';
      });
      if (matches.isNotEmpty) {
        return matches.first.path;
      }
    }
    return null;
  }
}
