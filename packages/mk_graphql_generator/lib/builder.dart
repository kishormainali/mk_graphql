import 'dart:async';
import 'dart:io';
import 'package:build/build.dart';
import 'package:path/path.dart' as p;
import 'src/config/builder_options.dart';
import 'src/generator/orchestrator/generator_orchestrator.dart';
import 'src/parser/graphql_parser.dart';
import 'src/parser/schema_memo.dart';
import 'src/validation/operation_validator.dart';

Builder mkGraphQLBuilder(BuilderOptions options) => MkGraphQLBuilder(options);

/// Generates one library per `.graphql`/`.gql` file —
/// `generated/{file}.gql.dart` beside it — plus the schema file's shared
/// enums, inputs and models.
class MkGraphQLBuilder implements Builder {
  final MkGraphQLConfig config;

  /// Fixed by the configuration alone, never by what the files contain:
  /// `build_runner` reads this once, so anything derived from file contents
  /// would be wrong as soon as `watch` saw an edit or a new file.
  @override
  final Map<String, List<String>> buildExtensions;

  bool _warnedSchemaOutsideSources = false;

  factory MkGraphQLBuilder([BuilderOptions? options]) {
    final config = MkGraphQLConfig.fromOptions(
      options ?? BuilderOptions.empty,
    );
    return MkGraphQLBuilder._(config, _extensionsFor(config));
  }

  MkGraphQLBuilder._(this.config, this.buildExtensions);

  static Map<String, List<String>> _extensionsFor(MkGraphQLConfig config) {
    final extensions = <String, List<String>>{
      for (final type in const ['graphql', 'gql'])
        '{{dir}}/{{file}}.$type': ['{{dir}}/generated/{{file}}.gql.dart'],
    };

    // The schema file's extra outputs. build_runner rejects an output declared
    // twice, so its library is listed here only when it isn't the one the
    // patterns above already give.
    List<String> shared(String dir) => [
          for (final category in const ['enums', 'inputs', 'models'])
            '$dir/$category/$category.dart',
        ];
    final schemaPath = config.schemaPath;
    if (schemaPath != null) {
      final schema = _posix(schemaPath);
      final dir = p.posix.dirname(schema);
      final sharedDir = _posix(
        config.sharedDir ?? p.join(p.dirname(schemaPath), 'generated'),
      );
      final library = p.posix.normalize(p.posix.join(
        sharedDir,
        '${p.posix.basenameWithoutExtension(schema)}.gql.dart',
      ));
      final patternLibrary = dir == '.'
          ? null
          : p.posix.join(
              dir,
              'generated',
              '${p.posix.basenameWithoutExtension(schema)}.gql.dart',
            );
      extensions['^$schema'] = [
        ...shared(sharedDir),
        if (library != patternLibrary) library,
      ];
    } else {
      for (final type in const ['graphql', 'gql']) {
        extensions['{{dir}}/schema.$type'] = shared('{{dir}}/generated');
      }
    }
    return extensions;
  }

  static String _posix(String path) =>
      p.posix.normalize(path.replaceAll('\\', '/'));

  /// Why [inputPath] can't be built, or null if it can.
  ///
  /// A schema that is neither configured nor present when the builder starts
  /// (one added during `watch`, say) only has outputs declared beside itself,
  /// so writing them to a `shared_dir` elsewhere would fail the build.
  String? skipReason(String inputPath) {
    final name = p.posix.basenameWithoutExtension(inputPath);
    if (config.schemaPath != null ||
        config.sharedDir == null ||
        name != 'schema') {
      return null;
    }
    return 'mk_graphql_generator: skipping $inputPath. `shared_dir` is set, '
        'but no schema was known when the builder started. Set `schema_path` '
        'in build.yaml, or restart the build.';
  }

  @override
  Future<void> build(BuildStep buildStep) async {
    final inputId = buildStep.inputId;
    final isSchema =
        config.schemaPath != null && _posix(config.schemaPath!) == inputId.path;
    // Only the package's own sources (the patterns match anywhere).
    if (!inputId.path.startsWith('lib/') && !isSchema) return;
    final skip = skipReason(inputId.path);
    if (skip != null) {
      log.severe(skip);
      return;
    }
    final content = await buildStep.readAsString(inputId);
    final schemaPath = config.schemaPath;
    final sharedDir = config.sharedDir;

    String? schemaContent;
    if (schemaPath != null &&
        p.normalize(schemaPath) != p.normalize(inputId.path)) {
      final schemaAssetId = AssetId(inputId.package, schemaPath);
      if (await buildStep.canRead(schemaAssetId)) {
        schemaContent = await buildStep.readAsString(schemaAssetId);
      } else {
        try {
          if (!_warnedSchemaOutsideSources) {
            _warnedSchemaOutsideSources = true;
            log.warning(
              'mk_graphql_generator: schema $schemaPath is outside the '
              "build's visible sources, so it is read directly from disk and "
              'build_runner does not track it — editing it will not trigger '
              'a rebuild (in `watch` too). Move it under lib/ or add it to '
              'this target\'s `sources` in build.yaml.',
            );
          }
          schemaContent = File(schemaPath).readAsStringSync();
        } catch (e, st) {
          log.warning(
            'mk_graphql_generator: could not read schema file $schemaPath '
            'for ${inputId.path} — generating without schema-derived types '
            '(utility selection sets, enums, custom scalars) for this file.',
            e,
            st,
          );
        }
      }
    }

    final parsed = ParsedGraphQLDocument.parse(content);

    if (config.validate != ValidationMode.off && schemaContent != null) {
      final issues = validateOperations(
        document: parsed.ast,
        schema: SchemaMemo.parse(schemaContent).ast,
        customScalars: config.scalars.keys.toSet(),
      );
      final stop = reportValidation(
        path: inputId.path,
        issues: issues,
        mode: config.validate,
        onError: log.severe,
        onWarning: log.warning,
      );
      if (stop) return;
    }

    final bundle = await GeneratorOrchestrator.generateForGraphQLFile(
      content: content,
      inputPath: inputId.path,
      schemaPath: schemaPath,
      sharedDir: sharedDir,
      schemaContent: schemaContent,
      packageName: inputId.package,
      customScalars: config.scalars,
      useCache: config.cache,
      freezedPatterns: config.freezedPatterns,
      schemaOperations: config.schemaOperations,
      schemaModels: config.schemaModels,
      maxSelectionDepth: config.maxSelectionDepth,
      preParsed: parsed,
    );

    final baseDir = p.dirname(inputId.path);

    for (final entry in bundle.files.entries) {
      final targetPath = p.normalize(p.join(baseDir, entry.key));
      final outputId = AssetId(inputId.package, targetPath);
      await buildStep.writeAsString(outputId, entry.value);
    }
  }
}
