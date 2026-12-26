import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:gql/ast.dart';
import 'package:gql/language.dart';
import 'package:recase/recase.dart';
import 'package:dart_style/dart_style.dart';
import '../../cache/generator_cache.dart';
import '../../parser/graphql_parser.dart';
import '../../parser/inline_fragment_types.dart';
import '../../parser/introspection_types.dart';
import '../../parser/schema_memo.dart';
import '../../parser/schema_selection.dart';
import '../dart_codegen.dart' as codegen;
import '../schema/schema_generator.dart';
import '../schema/schema_utility_generator.dart';

class GeneratedBundle {
  final Map<String, String> files; // relative path -> file content

  GeneratedBundle({required this.files});

  String get varCode =>
      files.values.where((c) => c.contains('Vars')).join('\n');
  String get modelCode => files.values
      .where((c) => c.contains('Model') || c.contains('enum '))
      .join('\n');
  String get reqCode => files.values
      .where((c) => c.contains('Req extends GraphQLRequest'))
      .join('\n');
  String get barrelCode => files.entries
      .where((e) => e.key.endsWith('.gql.dart'))
      .map((e) => e.value)
      .join('\n');
}

/// Everything derived once, up front, from [content]/[schemaContent] and
/// the builder's path options — shared read-only context for every stage
/// of [GeneratorOrchestrator.generateForGraphQLFile] below (schema shared
/// files, schema utilities, per-operation generation, and root barrel
/// assembly all need most of these same values).
typedef _GenContext = ({
  ParsedGraphQLDocument parsed,
  String fileName,
  bool isSchemaFile,
  String inputDir,
  String resolvedSharedDir,
  String schemaGeneratedDir,
  String sharedPrefix,
  ParsedGraphQLDocument? schemaParsed,
  Map<String, ObjectTypeDefinitionNode> schemaObjectTypesByName,
  Map<String, UnionTypeDefinitionNode> schemaUnionTypesByName,
  Map<String, InterfaceTypeDefinitionNode> schemaInterfaceTypesByName,
  Set<String> enumNames,
  Set<String> inputNames,
  Set<String> scalarNames,
  Set<String> sharedModelNames,
  SchemaSelection? selection,
});

/// What [GeneratorOrchestrator._generateOperations] produced, for
/// [GeneratorOrchestrator._generateRootBarrel] to assemble into the file's
/// library: the operation, fragment and request classes, and the
/// `GraphQLClient` extension.
typedef _OperationsResult = ({
  String classesText,
  String fileOpExtensionsText,
});

/// Hands out the class names of one generated library, which must be unique
/// across every operation and fragment of a file.
class _ClassNames {
  final _taken = <String>{};

  void reserve(Iterable<String> names) => _taken.addAll(names);

  /// [preferred], numbered if another class already has that name.
  String claim(String preferred) {
    var name = preferred;
    for (var i = 2; !_taken.add(name); i++) {
      name = '$preferred$i';
    }
    return name;
  }
}

/// One selection of a field, with the `@include`/`@skip` directives on it and
/// on every fragment between it and the selection set being collected.
typedef _Occurrence = ({FieldNode field, List<DirectiveNode> conditions});

class GeneratorOrchestrator {
  static Future<GeneratedBundle> generateForGraphQLFile({
    required String content,
    required String inputPath,
    String? schemaPath,
    String? sharedDir,
    // Raw schema SDL content for AST scanning. When provided the generator
    // resolves selection-set types against the real schema instead of
    // falling back to name-based heuristics.
    String? schemaContent,
    // The consuming project's own pub package name. When provided, imports
    // between generated files are emitted as `package:$packageName/...`
    // instead of relative paths — stable regardless of nesting depth.
    String? packageName,
    Map<String, String> customScalars = const {},
    bool useCache = true,
    // Keep freezed's `map`/`when` pattern methods on generated classes.
    bool freezedPatterns = false,
    // The schema root fields to generate requests, client methods and models
    // for; null for all of them.
    Set<String>? schemaOperations,
    // Generate models for every schema type, not just those reached.
    bool schemaModels = false,
    // How many object levels deep a selection built from the schema goes.
    int maxSelectionDepth = 6,
    // Reuses an already-parsed document instead of parsing [content] again
    // on a [GeneratorCache] miss — [MkGraphQLBuilder] has one from
    // validating it.
    ParsedGraphQLDocument? preParsed,
  }) async {
    // Only process .graphql or .gql files
    if (!inputPath.endsWith('.graphql') && !inputPath.endsWith('.gql')) {
      return GeneratedBundle(files: const {});
    }

    String? cacheKey;
    if (useCache) {
      cacheKey = GeneratorCache.computeKey(
        inputPath: inputPath,
        content: content,
        schemaContent: schemaContent,
        sharedDir: sharedDir,
        packageName: packageName,
        customScalars: customScalars,
        freezedPatterns: freezedPatterns,
        schemaOperations: schemaOperations,
        schemaModels: schemaModels,
        maxSelectionDepth: maxSelectionDepth,
      );
      final cached = GeneratorCache.get(cacheKey);
      if (cached != null) {
        return cached;
      }
    }

    final parsed = preParsed ?? ParsedGraphQLDocument.parse(content);
    final ctx = _resolveGenerationContext(
      parsed: parsed,
      inputPath: inputPath,
      schemaPath: schemaPath,
      sharedDir: sharedDir,
      schemaContent: schemaContent,
      schemaOperations: schemaOperations,
      schemaModels: schemaModels,
      usesIntrospection: _introspection.hasMatch(content),
    );
    // Reported by the schema file only, not again by every operation file.
    final unknown = ctx.selection?.unknownFields ?? const {};
    if (ctx.isSchemaFile && unknown.isNotEmpty) {
      throw FormatException(
        'schema_operations lists ${unknown.join(', ')}: the schema has no '
        'Query, Mutation or Subscription field of that name.',
      );
    }

    final files = <String, String>{};

    // 1. Schema utilities (Req / Vars / extension from Query & Mutation fields).
    // First, as the models depend on what the selections leave out.
    final omitted = <SchemaField>{};
    final aliased = <SchemaField>{};
    final schemaUtilCode = _generateSchemaUtilitiesCode(ctx,
        customScalars: customScalars,
        freezedPatterns: freezedPatterns,
        maxSelectionDepth: maxSelectionDepth,
        omitted: omitted,
        aliased: aliased);

    // 2-4. Schema-derived shared files → {sharedPrefix}enums|inputs|models
    _generateSchemaSharedFiles(ctx, files,
        packageName: packageName,
        customScalars: customScalars,
        freezedPatterns: freezedPatterns,
        omitted: omitted,
        aliased: aliased);

    // 5. Operations from feature .graphql / .gql files
    final ops = _generateOperations(ctx,
        customScalars: customScalars,
        freezedPatterns: freezedPatterns,
        maxSelectionDepth: maxSelectionDepth);

    // 6. Root barrel file: generated/{fileName}.gql.dart
    _generateRootBarrel(
      ctx,
      files,
      schemaUtilCode: schemaUtilCode,
      ops: ops,
      packageName: packageName,
    );

    // Format all generated Dart code
    final formattedFiles = await _formatGeneratedFiles(files);

    final bundle = GeneratedBundle(files: formattedFiles);
    if (useCache && cacheKey != null) {
      GeneratorCache.put(cacheKey, bundle);
    }
    return bundle;
  }

  /// Resolves every path/name-set derived from [inputPath]'s location, the
  /// schema/shared-dir options, and (when this isn't the schema file
  /// itself) [schemaContent] — the read-only inputs every later generation
  /// stage needs.
  static _GenContext _resolveGenerationContext({
    required ParsedGraphQLDocument parsed,
    required String inputPath,
    String? schemaPath,
    String? sharedDir,
    String? schemaContent,
    Set<String>? schemaOperations,
    required bool schemaModels,
    required bool usesIntrospection,
  }) {
    // A file is the schema when its path matches schemaPath or its basename is 'schema'
    final fileName = p.basenameWithoutExtension(inputPath);
    final resolvedSchemaPath =
        schemaPath ?? p.join(p.dirname(inputPath), 'schema.graphql');
    final isSchemaFile = _isSchemaFile(inputPath, schemaPath);

    final schemaDir = p.dirname(resolvedSchemaPath);
    final inputDir = p.dirname(inputPath);

    final resolvedSharedDir = sharedDir != null && sharedDir.trim().isNotEmpty
        ? p.normalize(sharedDir.trim())
        : p.normalize(p.join(schemaDir, 'generated'));
    final schemaGeneratedDir = resolvedSharedDir.replaceAll('\\', '/');

    final sharedRelPath = p
        .normalize(p.relative(resolvedSharedDir, from: inputDir))
        .replaceAll('\\', '/');
    final sharedPrefix = sharedRelPath == '.' ? '' : '$sharedRelPath/';

    // -----------------------------------------------------------------------
    // Parse schema AST for type resolution
    // -----------------------------------------------------------------------
    // For a schema file we use the parsed content itself.
    // For feature files we use the provided schemaContent (loaded by builder).
    ParsedGraphQLDocument? schemaParsed;
    if (isSchemaFile) {
      schemaParsed = parsed; // schema IS its own type source
    } else if (schemaContent != null && schemaContent.isNotEmpty) {
      try {
        schemaParsed = SchemaMemo.parse(schemaContent);
        if (usesIntrospection) {
          final query = schemaParsed.roots[OperationType.query]!;
          schemaParsed =
              SchemaMemo.parse('$schemaContent\n${introspectionTypes(query)}');
        }
      } catch (e) {
        stderr.writeln(
          'mk_graphql_generator: failed to parse schema for $inputPath '
          '($e) — generating without schema-derived types (utility '
          'selection sets, enums, custom scalars) for this file.',
        );
      }
    }

    // Fast-lookup maps keyed by GraphQL type name
    final schemaObjectTypesByName = <String, ObjectTypeDefinitionNode>{
      for (final t in schemaParsed?.objectTypes ?? <ObjectTypeDefinitionNode>[])
        t.name.value: t,
    };

    final schemaUnionTypesByName = <String, UnionTypeDefinitionNode>{
      for (final u in schemaParsed?.unionTypes ?? <UnionTypeDefinitionNode>[])
        u.name.value: u,
    };

    final schemaInterfaceTypesByName = <String, InterfaceTypeDefinitionNode>{
      for (final i
          in schemaParsed?.interfaceTypes ?? <InterfaceTypeDefinitionNode>[])
        i.name.value: i,
    };

    // Merged enum / input name sets (schema + feature file)
    final enumNames = <String>{
      ...parsed.enumTypes.map((e) => e.name.value.pascalCase),
      ...(schemaParsed?.enumTypes ?? <EnumTypeDefinitionNode>[])
          .map((e) => e.name.value.pascalCase),
    };
    final inputNames = <String>{
      ...parsed.inputTypes.map((i) => i.name.value.pascalCase),
      ...(schemaParsed?.inputTypes ?? <InputObjectTypeDefinitionNode>[])
          .map((i) => i.name.value.pascalCase),
    };
    final scalarNames = <String>{
      ...parsed.scalarTypes.map((s) => s.name.value),
      ...(schemaParsed?.scalarTypes ?? <ScalarTypeDefinitionNode>[])
          .map((s) => s.name.value),
    };

    // Schema file only: operations never use the schema-wide models, and
    // exporting them from operation libraries would make freezed redo every
    // operation on any schema change.
    final selection = isSchemaFile
        ? SchemaSelection.of(parsed, schemaOperations, allModels: schemaModels)
        : null;

    // Names of the shared `{Type}Model` classes declared in the schema's
    // models.dart barrel (excludes root Query/Mutation/Subscription, which
    // never get their own generated model class); empty means there is no
    // such file. Only consumed by the schema-driven client extension
    // (_generateSchemaUtilitiesCode) — per-operation response models
    // (_generateOperations) are always scoped to the operation's own
    // selection.
    final sharedModelNames = <String>{
      for (final name in selection?.modelTypeNames ?? const <String>[])
        '${name.pascalCase}Model',
    };

    return (
      parsed: parsed,
      fileName: fileName,
      isSchemaFile: isSchemaFile,
      inputDir: inputDir,
      resolvedSharedDir: resolvedSharedDir,
      schemaGeneratedDir: schemaGeneratedDir,
      sharedPrefix: sharedPrefix,
      schemaParsed: schemaParsed,
      schemaObjectTypesByName: schemaObjectTypesByName,
      schemaUnionTypesByName: schemaUnionTypesByName,
      schemaInterfaceTypesByName: schemaInterfaceTypesByName,
      enumNames: enumNames,
      inputNames: inputNames,
      scalarNames: scalarNames,
      sharedModelNames: sharedModelNames,
      selection: selection,
    );
  }

  /// Schema-only: emits `{sharedPrefix}enums/enums.dart`,
  /// `{sharedPrefix}inputs/inputs.dart`, and `{sharedPrefix}models/models.dart`
  /// (each only if the schema actually declares that kind of type) directly
  /// into [files]. A feature file contributes nothing here — its enum/input
  /// references resolve against these same shared barrels instead.
  static void _generateSchemaSharedFiles(
    _GenContext ctx,
    Map<String, String> files, {
    String? packageName,
    Map<String, String> customScalars = const {},
    required bool freezedPatterns,
    required Set<SchemaField> omitted,
    required Set<SchemaField> aliased,
  }) {
    // 1. Enums  → {sharedPrefix}enums/enums.dart
    if (ctx.isSchemaFile && ctx.parsed.enumTypes.isNotEmpty) {
      final enumFilesMap = SchemaGenerator.generateEnums(ctx.parsed.enumTypes);
      enumFilesMap.forEach((path, code) {
        files['${ctx.sharedPrefix}$path'] = code;
      });
    }

    // 2. Inputs → {sharedPrefix}inputs/inputs.dart
    if (ctx.isSchemaFile && ctx.parsed.inputTypes.isNotEmpty) {
      final inputFilesMap = SchemaGenerator.generateInputs(
        ctx.parsed.inputTypes,
        ctx.enumNames,
        ctx.inputNames,
        scalarNames: ctx.scalarNames,
        customScalars: customScalars,
        packageName: packageName,
        generatedDir: ctx.schemaGeneratedDir,
        freezedPatterns: freezedPatterns,
      );
      inputFilesMap.forEach((path, code) {
        files['${ctx.sharedPrefix}$path'] = code;
      });
    }

    // 3. Object types → {sharedPrefix}models/models.dart
    //
    // These full-schema `{Type}Model` classes are consumed only by the
    // schema-driven client extension (_generateSchemaUtilitiesCode), which
    // fetches an entire type with no field selection to work from.
    // Per-operation response models (_generateOperations) never reuse
    // these — each .graphql selection gets its own model scoped to
    // exactly the fields it queried.
    if (ctx.isSchemaFile && ctx.sharedModelNames.isNotEmpty) {
      final objectFilesMap = SchemaGenerator.generateObjectTypes(
        ctx.selection!.modelObjects,
        ctx.enumNames,
        ctx.inputNames,
        scalarNames: ctx.scalarNames,
        customScalars: customScalars,
        packageName: packageName,
        generatedDir: ctx.schemaGeneratedDir,
        unions: ctx.selection!.unions,
        interfaces: ctx.selection!.interfaces,
        rootNames: ctx.selection!.rootNames,
        omitted: omitted,
        aliased: aliased,
        freezedPatterns: freezedPatterns,
      );
      objectFilesMap.forEach((path, code) {
        files['${ctx.sharedPrefix}$path'] = code;
      });
    }
  }

  /// Emits the `SchemaGraphQLClientExtension` (a Req/Vars/client-method
  /// triple per Query/Mutation field) — empty when the schema declares
  /// neither, so the root barrel knows to skip the freezed `part`
  /// directives entirely.
  static String _generateSchemaUtilitiesCode(
    _GenContext ctx, {
    Map<String, String> customScalars = const {},
    required bool freezedPatterns,
    required int maxSelectionDepth,
    required Set<SchemaField> omitted,
    required Set<SchemaField> aliased,
  }) {
    final objectTypes =
        ctx.isSchemaFile ? ctx.selection!.objectTypes : ctx.parsed.objectTypes;
    final hasOperations = objectTypes.any((o) =>
        ctx.parsed.roots.containsValue(o.name.value) && o.fields.isNotEmpty);
    if (!hasOperations) return '';

    return SchemaUtilityGenerator.generateSchemaUtilities(
      freezedPatterns: freezedPatterns,
      objectTypes: objectTypes,
      enumNames: ctx.enumNames,
      inputNames: ctx.inputNames,
      scalarNames: ctx.scalarNames,
      customScalars: customScalars,
      unionTypes: ctx.parsed.unionTypes,
      interfaceTypes: ctx.parsed.interfaceTypes,
      roots: ctx.parsed.roots,
      maxSelectionDepth: maxSelectionDepth,
      omitted: omitted,
      aliased: aliased,
    );
  }

  /// Feature-file work: every operation in [ctx.parsed] contributes its Vars,
  /// selection-scoped response models and Req class, plus a client extension;
  /// spread fragments contribute their shared classes once.
  static _OperationsResult _generateOperations(
    _GenContext ctx, {
    Map<String, String> customScalars = const {},
    required bool freezedPatterns,
    required int maxSelectionDepth,
  }) {
    final classesBuffer = StringBuffer();
    final fileOpExtensions = StringBuffer();

    // Named fragments in this file are the only sanctioned way a response
    // model is shared across operations — generated once, on first use.
    final roots = ctx.schemaParsed?.roots ?? ParsedGraphQLDocument.defaultRoots;
    final fragmentTypes = InlineFragmentTypes(
      objectTypes: ctx.schemaObjectTypesByName,
      interfaceTypes: ctx.schemaInterfaceTypesByName,
      roots: roots,
    );
    final fragmentsByName = <String, FragmentDefinitionNode>{
      for (final f in ctx.parsed.fragments)
        f.name.value: fragmentTypes.fragment(f),
    };
    final operations = [
      for (final op in ctx.parsed.operations) fragmentTypes.operation(op),
    ];
    final fragmentModelCache = <String, String>{};
    final fragmentClassNames = <String, String>{};
    final fragmentsBuffer = StringBuffer();

    // Fixed names are reserved first, so a nested selection class that would
    // spell the same is numbered instead of replacing one.
    final classNames = _ClassNames()
      ..reserve([
        for (final op in operations)
          for (final suffix in ['Vars', 'Model', 'Req'])
            '${op.name!.value.pascalCase}$suffix',
        for (final name in fragmentsByName.keys) '${name.pascalCase}Fragment',
      ]);

    if (ctx.parsed.operations.isNotEmpty) {
      final extClassName = '${ctx.fileName.pascalCase}GraphQLClientExtension';
      fileOpExtensions.write(codegen.declarationStart);
      fileOpExtensions.writeln(
          '/// Auto-generated Client Extension for operations in ${ctx.fileName}');
      fileOpExtensions.writeln('extension $extClassName on GraphQLClient {');

      for (final op in operations) {
        final sharedClassNames = <String, String>{};

        final rawName = op.name!.value;
        final name = rawName.pascalCase;
        final methodName = codegen.clientMethodName(rawName);

        final varsClassName = '${name}Vars';
        final modelClassName = '${name}Model';
        final reqClassName = '${name}Req';

        // 5a. Vars class
        final varFields = <String, FieldTypeInfo>{};
        for (final v in op.variableDefinitions) {
          final rawVarName = v.variable.name.value;
          varFields[rawVarName] = SchemaGenerator.parseInputType(
            v.type,
            v.defaultValue?.value,
            enumNames: ctx.enumNames,
            inputNames: ctx.inputNames,
            scalarNames: ctx.scalarNames,
            customScalars: customScalars,
          );
        }
        _generateFreezedClassWithTypes(
          freezedPatterns: freezedPatterns,
          className: varsClassName,
          fields: varFields,
          buffer: classesBuffer,
          includeIfNull: false,
        );

        // 5b. Selection models + root operation model
        //
        // Every selection gets a class scoped to exactly the fields this
        // operation queried, named by its path from the operation root
        // (e.g. GetCountryDetailsCountryModel) — never a schema-wide
        // {Type}Model. The only exception is a selection that is nothing
        // but a single fragment spread (`{ ...UserFields }`), which reuses
        // the shared `{Fragment}Fragment` class instead.
        final schemaRootType = ctx.schemaObjectTypesByName[roots[op.type]];

        // If an operation root field has no selection set but returns an object type,
        // auto-synthesize the selection set so neither the query nor the client extension fails.
        var effectiveOp = op;
        if (schemaRootType != null) {
          final updatedSelections = <SelectionNode>[];
          var opUpdated = false;
          for (final sel in op.selectionSet.selections) {
            if (sel is FieldNode && sel.selectionSet == null) {
              final schemaFieldDef = schemaRootType.fields
                  .where((f) => f.name.value == sel.name.value)
                  .firstOrNull;
              final schemaTypeName = schemaFieldDef != null
                  ? SchemaGenerator.unwrapTypeName(schemaFieldDef.type)
                  : null;
              if (schemaTypeName != null &&
                  (ctx.schemaObjectTypesByName.containsKey(schemaTypeName) ||
                      ctx.schemaUnionTypesByName.containsKey(schemaTypeName) ||
                      ctx.schemaInterfaceTypesByName
                          .containsKey(schemaTypeName))) {
                final autoSel = SchemaUtilityGenerator.buildSelectionSetNode(
                  type: schemaFieldDef!.type,
                  objectTypesByName: ctx.schemaObjectTypesByName,
                  unionTypesByName: ctx.schemaUnionTypesByName,
                  interfaceTypesByName: ctx.schemaInterfaceTypesByName,
                  enumNames: ctx.enumNames,
                  inputNames: ctx.inputNames,
                  scalarNames: ctx.scalarNames,
                  customScalars: customScalars,
                  rootNames: roots.values.toSet(),
                  maxDepth: maxSelectionDepth,
                );
                if (autoSel != null) {
                  updatedSelections.add(FieldNode(
                    name: sel.name,
                    alias: sel.alias,
                    arguments: sel.arguments,
                    directives: sel.directives,
                    selectionSet: autoSel,
                  ));
                  opUpdated = true;
                  continue;
                }
              }
            }
            updatedSelections.add(sel);
          }
          if (opUpdated) {
            effectiveOp = OperationDefinitionNode(
              type: op.type,
              name: op.name,
              variableDefinitions: op.variableDefinitions,
              directives: op.directives,
              selectionSet: SelectionSetNode(selections: updatedSelections),
            );
          }
        }

        final selectionBuffer = StringBuffer();
        final rootFields = <String, FieldTypeInfo>{};

        for (final sel in _collectEffectiveFields(
            effectiveOp.selectionSet, fragmentsByName)) {
          final fieldName = sel.alias?.value ?? sel.name.value;
          final schemaFieldDef = schemaRootType?.fields
              .where((f) => f.name.value == sel.name.value)
              .firstOrNull;
          final hasConditionalDirective = sel.directives
              .any((d) => d.name.value == 'include' || d.name.value == 'skip');

          if (sel.selectionSet != null) {
            final schemaTypeName = schemaFieldDef != null
                ? SchemaGenerator.unwrapTypeName(schemaFieldDef.type)
                : null;

            final targetModelName = _resolveSelectionModel(
              freezedPatterns: freezedPatterns,
              baseName: '$name${fieldName.pascalCase}',
              selectionSet: sel.selectionSet!,
              schemaTypeName: schemaTypeName,
              buffer: selectionBuffer,
              sharedClassNames: sharedClassNames,
              enumNames: ctx.enumNames,
              inputNames: ctx.inputNames,
              scalarNames: ctx.scalarNames,
              customScalars: customScalars,
              schemaObjectTypesByName: ctx.schemaObjectTypesByName,
              unionTypesByName: ctx.schemaUnionTypesByName,
              interfaceTypesByName: ctx.schemaInterfaceTypesByName,
              fragmentsByName: fragmentsByName,
              fragmentModelCache: fragmentModelCache,
              fragmentClassNames: fragmentClassNames,
              fragmentsBuffer: fragmentsBuffer,
              classNames: classNames,
            );

            final isRequired = !hasConditionalDirective &&
                (schemaFieldDef?.type.isNonNull ?? false);
            final dartType = schemaFieldDef != null
                ? _formatTypeStructure(schemaFieldDef.type, targetModelName)
                : targetModelName;

            rootFields[fieldName] = _describedBy(schemaFieldDef,
                FieldTypeInfo(dartType: dartType, isRequired: isRequired));
          } else {
            // Scalar / enum field at root level
            if (schemaFieldDef != null) {
              final parsed = SchemaGenerator.parseFieldType(
                schemaFieldDef.type,
                enumNames: ctx.enumNames,
                inputNames: ctx.inputNames,
                scalarNames: ctx.scalarNames,
                customScalars: customScalars,
              );
              rootFields[fieldName] = _describedBy(schemaFieldDef,
                  hasConditionalDirective ? parsed.optional : parsed);
            } else {
              rootFields[fieldName] = FieldTypeInfo(
                  dartType: _inferScalarType(fieldName), isRequired: false);
            }
          }
        }

        // Always generate the operation-level data class (e.g. GetUserModel)
        _generateFreezedClassWithTypes(
          freezedPatterns: freezedPatterns,
          className: modelClassName,
          fields: rootFields,
          buffer: selectionBuffer,
        );
        classesBuffer.write(selectionBuffer);

        // 5c. Request class
        // The request document sent over the wire must also carry the text
        // of every fragment this operation (transitively) spreads — the
        // server has no idea what `...ContinentBasic` means otherwise.
        final usedFragmentNames = _collectUsedFragmentNames(
            effectiveOp.selectionSet, fragmentsByName);
        final opDoc = [
          printNode(effectiveOp),
          for (final fragName in usedFragmentNames)
            printNode(fragmentsByName[fragName]!),
        ].join('\n\n');
        _generateFreezedRequest(
          freezedPatterns: freezedPatterns,
          reqClassName: reqClassName,
          varsClassName: varsClassName,
          modelClassName: modelClassName,
          docStr: opDoc,
          operationName: rawName,
          parseDataExpr: '$modelClassName.fromJson(json)',
          buffer: classesBuffer,
        );

        // 5e. Client extension methods
        final emitMethods = op.type == OperationType.subscription
            ? codegen.emitSubscriptionMethod
            : codegen.emitOperationMethodTriple;
        fileOpExtensions.writeln(emitMethods(
          methodName: methodName,
          modelClassName: modelClassName,
          reqClassName: reqClassName,
          varsClassName: varsClassName,
          args: varFields,
        ));
      }

      fileOpExtensions.writeln('}');
      fileOpExtensions.writeln();
    }

    classesBuffer.write(fragmentsBuffer);

    return (
      classesText: classesBuffer.toString(),
      fileOpExtensionsText: fileOpExtensions.toString(),
    );
  }

  /// Assembles the file's library (`generated/{fileName}.gql.dart`, or
  /// `{sharedPrefix}{fileName}.gql.dart` for the schema file itself): shared
  /// schema-type imports and exports, the `part`s, the schema utilities, the
  /// operation classes and the client extension — directly into [files].
  static void _generateRootBarrel(
    _GenContext ctx,
    Map<String, String> files, {
    required String schemaUtilCode,
    required _OperationsResult ops,
    String? packageName,
  }) {
    final classes = schemaUtilCode + ops.classesText;
    // What this library's own code refers to — decides which imports (not
    // exports, which stay unconditional for convenience) are needed.
    // Descriptions may mention any type.
    final usage = (classes + ops.fileOpExtensionsText)
        .replaceAll(RegExp(r'^\s*///.*$', multiLine: true), '');

    final targetGeneratedDir = ctx.isSchemaFile
        ? ctx.resolvedSharedDir
        : p.join(ctx.inputDir, 'generated');
    String shared(String category) => ctx.isSchemaFile
        ? '$category/$category.dart'
        : _importFor(
            packageName,
            p.join(ctx.resolvedSharedDir, category, '$category.dart'),
            targetGeneratedDir,
          );
    // (category, type names it declares, whether the schema declares any)
    final categories = [
      (
        'enums',
        ctx.enumNames,
        ctx.isSchemaFile
            ? ctx.parsed.enumTypes.isNotEmpty
            : ctx.enumNames.isNotEmpty,
      ),
      (
        'inputs',
        ctx.inputNames,
        ctx.isSchemaFile
            ? ctx.parsed.inputTypes.isNotEmpty
            : ctx.inputNames.isNotEmpty,
      ),
      (
        'models',
        ctx.sharedModelNames,
        ctx.sharedModelNames.isNotEmpty,
      ),
    ];

    final buffer = StringBuffer();
    buffer.writeln('// GENERATED CODE - DO NOT MODIFY BY HAND');
    buffer.writeln(codegen.ignoresFor(classes));

    // Enum and input names win over same-named exports of mk_graphql (a
    // schema may well declare `Link` or `Response`); hiding one it doesn't
    // export is harmless but warns.
    final hidden = [
      for (final name in {...ctx.enumNames, ...ctx.inputNames})
        if (!_runtimeNames.contains(name) && _referencesAny(classes, [name]))
          name,
    ]..sort();
    if (hidden.isNotEmpty) {
      buffer.writeln('// ignore_for_file: undefined_hidden_name');
    }

    if (classes.isNotEmpty) {
      buffer.writeln(
          "import 'package:freezed_annotation/freezed_annotation.dart';");
    }
    if (usage.isNotEmpty) {
      buffer.writeln("import 'package:mk_graphql/mk_graphql.dart'"
          "${hidden.isEmpty ? '' : ' hide ${hidden.join(', ')}'};");
    }

    for (final (category, names, declared) in categories) {
      if (!declared) continue;
      // Operations written in the schema file never use the schema-wide
      // models either, and one may share a name with an operation's own class.
      final referring = category == 'models' ? schemaUtilCode : usage;
      if (_referencesAny(referring, names)) {
        buffer.writeln("import '${shared(category)}';");
      }
      buffer.writeln("export '${shared(category)}';");
    }

    buffer.writeln();
    if (classes.isNotEmpty) {
      buffer.writeln("part '${ctx.fileName}.gql.freezed.dart';");
      buffer.writeln("part '${ctx.fileName}.gql.g.dart';");
      buffer.writeln();
      buffer.write(schemaUtilCode);
      buffer.write(ops.classesText);
      if (classes.contains('toJson: _upload')) {
        buffer.writeln(codegen.uploadConverter);
      }
    }

    if (ops.fileOpExtensionsText.isNotEmpty) {
      buffer.writeln(ops.fileOpExtensionsText);
    }

    final targetBarrelPath = ctx.isSchemaFile
        ? '${ctx.sharedPrefix}${ctx.fileName}.gql.dart'
        : 'generated/${ctx.fileName}.gql.dart';
    files[targetBarrelPath] = buffer.toString();
  }

  /// Names the generated code itself takes from `mk_graphql`.
  static const _runtimeNames = {
    'CancelToken',
    'DocumentNode',
    'ErrorPolicy',
    'FetchPolicy',
    'GraphQLClient',
    'GraphQLRequest',
    'RetryOptions',
    SchemaGenerator.uploadType,
  };

  /// Caps how many isolates [_formatGeneratedFiles] spawns: beyond this, the
  /// largest single declaration (a client extension) decides how long it
  /// takes, and more isolates only add overhead.
  static const _maxFormatWorkers = 4;

  /// Below this many characters, spawning isolates costs more than it saves.
  static const _minParallelFormatLength = 4000;

  /// Runs every generated library through `DartFormatter`, which takes most of
  /// the generator's time. Libraries are cut at [codegen.declarationStart]
  /// and the pieces — formatted alike alone or together — shared out over a
  /// few isolates by length, the best available proxy for their cost.
  static Future<Map<String, String>> _formatGeneratedFiles(
    Map<String, String> files,
  ) async {
    final pieces = [
      for (final code in files.values) ...code.split(codegen.declarationStart),
    ];
    final length = pieces.fold(0, (sum, piece) => sum + piece.length);
    final workers = length < _minParallelFormatLength
        ? 1
        : _maxFormatWorkers
            .clamp(1, Platform.numberOfProcessors)
            .clamp(1, pieces.length);

    final List<String> formatted;
    if (workers == 1) {
      formatted = _formatPieces(pieces);
    } else {
      final byLength = List.generate(pieces.length, (i) => i)
        ..sort((a, b) => pieces[b].length.compareTo(pieces[a].length));
      final shares = List.generate(workers, (_) => <int>[]);
      final costs = List.filled(workers, 0);
      for (final i in byLength) {
        var lightest = 0;
        for (var w = 1; w < workers; w++) {
          if (costs[w] < costs[lightest]) lightest = w;
        }
        shares[lightest].add(i);
        costs[lightest] += pieces[i].length;
      }
      formatted = List.filled(pieces.length, '');
      await Future.wait([
        for (final share in shares)
          _formatInIsolate([for (final i in share) pieces[i]]).then((results) {
            for (var n = 0; n < share.length; n++) {
              formatted[share[n]] = results[n];
            }
          }),
      ]);
    }

    var next = 0;
    return {
      for (final MapEntry(key: path, value: code) in files.entries)
        path: formatted
            .sublist(next, next += code.split(codegen.declarationStart).length)
            .join('\n'),
    };
  }

  // Its own function so that the isolate is sent [pieces] and nothing else.
  static Future<List<String>> _formatInIsolate(List<String> pieces) =>
      Isolate.run(() => _formatPieces(pieces));

  /// [pieces], formatted; one that can't be is left as it is rather than
  /// failing the build.
  static List<String> _formatPieces(List<String> pieces) {
    final formatter =
        DartFormatter(languageVersion: DartFormatter.latestLanguageVersion);
    return [
      for (final piece in pieces) _tryFormat(formatter, piece),
    ];
  }

  static String _tryFormat(DartFormatter formatter, String code) {
    try {
      return formatter.format(code);
    } catch (_) {
      return code;
    }
  }

  /// The configured [schemaPath] names the schema; without one, any file
  /// called `schema` is it.
  static bool _isSchemaFile(String inputPath, String? schemaPath) =>
      schemaPath != null
          ? p.normalize(inputPath) == p.normalize(schemaPath)
          : p.basenameWithoutExtension(inputPath) == 'schema';

  // ---------------------------------------------------------------------------
  // Code generation helpers
  // ---------------------------------------------------------------------------

  static void _generateFreezedClassWithTypes({
    required String className,
    required Map<String, FieldTypeInfo> fields,
    required StringBuffer buffer,
    // Variables classes must omit unset optional fields from toJson() rather
    // than sending them as explicit `null` — some GraphQL servers treat an
    // explicit null argument differently from an omitted one (e.g. an
    // omitted filter returns everything, an explicit `filter: null` can
    // resolve to no results). Applied per-field (not as a class-level
    // @JsonSerializable) since stacking that on these freezed 4.x classes
    // breaks fromJson generation for required fields.
    bool includeIfNull = true,
    List<String> implementsTypes = const [],
    required bool freezedPatterns,
  }) {
    buffer.writeln(codegen.emitDataClass(
      freezedPatterns: freezedPatterns,
      className: className,
      fields: fields,
      includeIfNull: includeIfNull,
      implementsTypes: implementsTypes,
    ));
  }

  static void _generateFreezedRequest({
    required String reqClassName,
    required String varsClassName,
    required String modelClassName,
    required String docStr,
    required String operationName,
    required String parseDataExpr,
    required StringBuffer buffer,
    required bool freezedPatterns,
  }) {
    buffer.writeln(codegen.emitDeclaration(codegen.freezedRequestClass(
      freezedPatterns: freezedPatterns,
      reqClassName: reqClassName,
      varsClassName: varsClassName,
      modelClassName: modelClassName,
      docStr: docStr,
      operationName: operationName,
      parseDataExpr: parseDataExpr,
    )));
  }

  // ---------------------------------------------------------------------------
  // Selection-scoped response model generator
  // ---------------------------------------------------------------------------

  static String _formatTypeStructure(TypeNode type, String customNamedType) {
    if (type is NamedTypeNode) {
      return customNamedType;
    } else if (type is ListTypeNode) {
      final element = _formatTypeStructure(type.type, customNamedType);
      return 'List<$element${type.type.isNonNull ? '' : '?'}>';
    }
    return customNamedType;
  }

  /// Returns the sole [FragmentSpreadNode] in [selectionSet] if that spread
  /// is the *only* selection (i.e. the selection is exactly `{ ...Frag }`),
  /// or `null` otherwise. A spread under `@include`/`@skip` doesn't count: the
  /// shared fragment class would require fields that may be left out.
  static FragmentSpreadNode? _asSoleFragmentSpread(
      SelectionSetNode selectionSet) {
    if (selectionSet.selections.length == 1) {
      final only = selectionSet.selections.first;
      if (only is FragmentSpreadNode &&
          _conditionsIn(only.directives).isEmpty) {
        return only;
      }
    }
    return null;
  }

  /// Flattens fragment spreads and inline fragments into their constituent
  /// fields so a query using `...SomeFragment` never silently loses fields.
  /// Every occurrence of a response key at this level — selected directly or
  /// contributed by a fragment — is merged into one field (see
  /// [_mergeFields]), in first-seen order. Type conditions are not
  /// distinguished here; unions and interfaces are split by member before
  /// this runs (see [_generateAbstractSelectionModel]).
  static List<FieldNode> _collectEffectiveFields(
    SelectionSetNode selectionSet,
    Map<String, FragmentDefinitionNode> fragmentsByName,
  ) {
    final byKey = <String, List<_Occurrence>>{};

    void visit(SelectionSetNode selSet, List<DirectiveNode> inherited) {
      for (final sel in selSet.selections) {
        if (sel is FieldNode) {
          (byKey[sel.alias?.value ?? sel.name.value] ??= []).add((
            field: sel,
            conditions: [...inherited, ..._conditionsIn(sel.directives)],
          ));
        } else if (sel is FragmentSpreadNode) {
          final fragment = fragmentsByName[sel.name.value];
          if (fragment != null) {
            visit(fragment.selectionSet,
                [...inherited, ..._conditionsIn(sel.directives)]);
          }
        } else if (sel is InlineFragmentNode) {
          visit(sel.selectionSet,
              [...inherited, ..._conditionsIn(sel.directives)]);
        }
      }
    }

    visit(selectionSet, const []);
    return [
      for (final occurrences in byKey.values)
        _mergeFields(occurrences, fragmentsByName),
    ];
  }

  /// One field standing for every [occurrences] of a response key, selecting
  /// the union of their sub-selections. Deeper levels merge when the merged
  /// selection is itself collected.
  ///
  /// `@include`/`@skip`, whether on the field or on a fragment around it: the
  /// merged field is conditional only if every occurrence is. When
  /// occurrences are conditioned differently, the field can arrive without a
  /// conditional occurrence's sub-fields, so that occurrence's conditions are
  /// pushed onto them (making them nullable unless another occurrence selects
  /// them unconditionally).
  static FieldNode _mergeFields(
    List<_Occurrence> occurrences,
    Map<String, FragmentDefinitionNode> fragmentsByName,
  ) {
    final first = occurrences.first.field;
    if (occurrences.length == 1) {
      final conditions = occurrences.single.conditions;
      // Nothing inherited from a fragment: the field already says it all.
      if (conditions.length == _conditionsIn(first.directives).length) {
        return first;
      }
      return _withDirectives(first, conditions, first.selectionSet);
    }

    final differentlyConditioned = occurrences
            .map((o) => (o.conditions.map(printNode).toSet().toList()..sort())
                .join(' '))
            .toSet()
            .length >
        1;
    // Identical selections need no combining, and keeping one as written
    // lets a sole `{ ...Fragment }` keep its shared fragment class.
    final sameSelection = occurrences
            .map((o) => o.field.selectionSet == null
                ? ''
                : printNode(o.field.selectionSet!))
            .toSet()
            .length ==
        1;

    var selectionSet = first.selectionSet;
    if (!sameSelection) {
      selectionSet = SelectionSetNode(selections: [
        for (final (:field, :conditions) in occurrences)
          if (field.selectionSet case final selected?)
            ...(differentlyConditioned && conditions.isNotEmpty
                    ? _withConditions(selected, conditions, fragmentsByName)
                    : selected)
                .selections,
      ]);
    }

    final alwaysPresent = occurrences.any((o) => o.conditions.isEmpty);
    return _withDirectives(
      first,
      alwaysPresent ? const [] : occurrences.first.conditions,
      selectionSet,
    );
  }

  /// [field] selecting [selectionSet], with [conditions] in place of its own
  /// `@include`/`@skip`.
  static FieldNode _withDirectives(
    FieldNode field,
    List<DirectiveNode> conditions,
    SelectionSetNode? selectionSet,
  ) =>
      FieldNode(
        name: field.name,
        alias: field.alias,
        arguments: field.arguments,
        directives: [
          for (final d in field.directives)
            if (!_isCondition(d)) d,
          ...conditions,
        ],
        selectionSet: selectionSet,
      );

  static bool _isCondition(DirectiveNode directive) =>
      directive.name.value == 'include' || directive.name.value == 'skip';

  /// The `@include`/`@skip` directives among [directives].
  static List<DirectiveNode> _conditionsIn(List<DirectiveNode> directives) =>
      directives.where(_isCondition).toList();

  /// [selectionSet] with [conditions] added to every field at this level,
  /// including those reached through fragments (spreads become inline
  /// fragments, keeping their type condition).
  static SelectionSetNode _withConditions(
    SelectionSetNode selectionSet,
    List<DirectiveNode> conditions,
    Map<String, FragmentDefinitionNode> fragmentsByName, [
    Set<String> expanding = const {},
  ]) {
    SelectionSetNode apply(SelectionSetNode set, Set<String> seen) =>
        _withConditions(set, conditions, fragmentsByName, seen);

    return SelectionSetNode(selections: [
      for (final sel in selectionSet.selections)
        if (sel is FieldNode)
          FieldNode(
            name: sel.name,
            alias: sel.alias,
            arguments: sel.arguments,
            directives: [...sel.directives, ...conditions],
            selectionSet: sel.selectionSet,
          )
        else if (sel is InlineFragmentNode)
          InlineFragmentNode(
            typeCondition: sel.typeCondition,
            directives: sel.directives,
            selectionSet: apply(sel.selectionSet, expanding),
          )
        else if (sel is FragmentSpreadNode &&
            fragmentsByName.containsKey(sel.name.value) &&
            !expanding.contains(sel.name.value))
          InlineFragmentNode(
            typeCondition: fragmentsByName[sel.name.value]!.typeCondition,
            directives: sel.directives,
            selectionSet: apply(
              fragmentsByName[sel.name.value]!.selectionSet,
              {...expanding, sel.name.value},
            ),
          )
        else
          sel,
    ]);
  }

  /// Transitively collects the names of every named fragment spread inside
  /// [selectionSet] — including fragments spread by other used fragments —
  /// so the operation's printed document can carry their definitions too.
  static Set<String> _collectUsedFragmentNames(
    SelectionSetNode selectionSet,
    Map<String, FragmentDefinitionNode> fragmentsByName,
  ) {
    final used = <String>{};

    void visit(SelectionSetNode selSet) {
      for (final sel in selSet.selections) {
        if (sel is FragmentSpreadNode) {
          if (used.add(sel.name.value)) {
            final fragment = fragmentsByName[sel.name.value];
            if (fragment != null) visit(fragment.selectionSet);
          }
        } else if (sel is FieldNode && sel.selectionSet != null) {
          visit(sel.selectionSet!);
        } else if (sel is InlineFragmentNode) {
          visit(sel.selectionSet);
        }
      }
    }

    visit(selectionSet);
    return used;
  }

  /// Generates (or reuses) the Dart class for [selectionSet], named by its
  /// path from the operation root (e.g. `GetCountryDetailsCountryModel`) so
  /// it can never collide with another operation's classes and is always
  /// scoped to exactly the fields that operation selected — never a
  /// schema-wide `{Type}Model`.
  ///
  /// The one exception: if [selectionSet] is nothing but a single fragment
  /// spread (`{ ...UserFields }`), the shared `{Fragment}Fragment` class is
  /// reused instead — named fragments are the only sanctioned way a
  /// response model is shared across operations.
  static String _resolveSelectionModel({
    required String baseName,
    required SelectionSetNode selectionSet,
    required String? schemaTypeName,
    required StringBuffer buffer,
    required Map<String, String> sharedClassNames,
    required Set<String> enumNames,
    required Set<String> inputNames,
    required Set<String> scalarNames,
    Map<String, String> customScalars = const {},
    required Map<String, ObjectTypeDefinitionNode> schemaObjectTypesByName,
    required Map<String, UnionTypeDefinitionNode> unionTypesByName,
    required Map<String, InterfaceTypeDefinitionNode> interfaceTypesByName,
    required Map<String, FragmentDefinitionNode> fragmentsByName,
    required Map<String, String> fragmentModelCache,
    required Map<String, String> fragmentClassNames,
    required StringBuffer fragmentsBuffer,
    required _ClassNames classNames,
    String suffix = 'Model',
    List<String> implementsTypes = const [],
    // Used as the class name as is (already reserved).
    String? fixedName,
    required bool freezedPatterns,
  }) {
    Set<String> possible(String typeName) =>
        _abstractMembers(
          typeName,
          unionTypesByName: unionTypesByName,
          interfaceTypesByName: interfaceTypesByName,
          schemaObjectTypesByName: schemaObjectTypesByName,
        ) ??
        {typeName};

    final soleSpread = _asSoleFragmentSpread(selectionSet);
    if (soleSpread != null) {
      final fragmentDef = fragmentsByName[soleSpread.name.value];
      // A fragment on only some of the types that may come back can't stand
      // for the whole selection.
      if (fragmentDef != null &&
          (schemaTypeName == null ||
              possible(fragmentDef.typeCondition.on.name.value)
                  .containsAll(possible(schemaTypeName)))) {
        return _getOrGenerateFragmentModel(
          freezedPatterns: freezedPatterns,
          fragmentDef: fragmentDef,
          enumNames: enumNames,
          inputNames: inputNames,
          scalarNames: scalarNames,
          customScalars: customScalars,
          schemaObjectTypesByName: schemaObjectTypesByName,
          unionTypesByName: unionTypesByName,
          interfaceTypesByName: interfaceTypesByName,
          fragmentsByName: fragmentsByName,
          fragmentModelCache: fragmentModelCache,
          fragmentClassNames: fragmentClassNames,
          fragmentsBuffer: fragmentsBuffer,
          classNames: classNames,
        );
      }
    }

    final preferred = fixedName ?? '$baseName$suffix';
    final existing = sharedClassNames[preferred];
    if (existing != null) return existing;
    final className = fixedName ?? classNames.claim(preferred);
    sharedClassNames[preferred] = className;

    final abstractMembers = _abstractMembers(
      schemaTypeName,
      unionTypesByName: unionTypesByName,
      interfaceTypesByName: interfaceTypesByName,
      schemaObjectTypesByName: schemaObjectTypesByName,
    );
    if (abstractMembers != null &&
        (unionTypesByName.containsKey(schemaTypeName) ||
            _hasTypeConditionedSelections(
                selectionSet, fragmentsByName, abstractMembers, possible))) {
      _generateAbstractSelectionModel(
        freezedPatterns: freezedPatterns,
        abstractName: schemaTypeName!,
        memberNames: abstractMembers,
        possible: possible,
        className: className,
        baseName: baseName,
        suffix: suffix,
        selectionSet: selectionSet,
        buffer: buffer,
        sharedClassNames: sharedClassNames,
        enumNames: enumNames,
        inputNames: inputNames,
        scalarNames: scalarNames,
        customScalars: customScalars,
        schemaObjectTypesByName: schemaObjectTypesByName,
        unionTypesByName: unionTypesByName,
        interfaceTypesByName: interfaceTypesByName,
        fragmentsByName: fragmentsByName,
        fragmentModelCache: fragmentModelCache,
        fragmentClassNames: fragmentClassNames,
        fragmentsBuffer: fragmentsBuffer,
        classNames: classNames,
      );
      return className;
    }

    final schemaFields = schemaTypeName == null
        ? null
        : (schemaObjectTypesByName[schemaTypeName]?.fields ??
            interfaceTypesByName[schemaTypeName]?.fields);
    final fields = <String, FieldTypeInfo>{};

    for (final child
        in _collectEffectiveFields(selectionSet, fragmentsByName)) {
      final childName = child.alias?.value ?? child.name.value;
      final childSchemaFieldDef = schemaFields
          ?.where((f) => f.name.value == child.name.value)
          .firstOrNull;
      final hasConditionalDirective = child.directives
          .any((d) => d.name.value == 'include' || d.name.value == 'skip');

      if (child.selectionSet != null) {
        final childSchemaTypeName = childSchemaFieldDef != null
            ? SchemaGenerator.unwrapTypeName(childSchemaFieldDef.type)
            : null;
        final childModel = _resolveSelectionModel(
          freezedPatterns: freezedPatterns,
          baseName: '$baseName${childName.pascalCase}',
          selectionSet: child.selectionSet!,
          schemaTypeName: childSchemaTypeName,
          buffer: buffer,
          sharedClassNames: sharedClassNames,
          enumNames: enumNames,
          inputNames: inputNames,
          scalarNames: scalarNames,
          customScalars: customScalars,
          schemaObjectTypesByName: schemaObjectTypesByName,
          unionTypesByName: unionTypesByName,
          interfaceTypesByName: interfaceTypesByName,
          fragmentsByName: fragmentsByName,
          fragmentModelCache: fragmentModelCache,
          fragmentClassNames: fragmentClassNames,
          fragmentsBuffer: fragmentsBuffer,
          classNames: classNames,
        );
        final isRequired = !hasConditionalDirective &&
            (childSchemaFieldDef?.type.isNonNull ?? false);
        final dartType = childSchemaFieldDef != null
            ? _formatTypeStructure(childSchemaFieldDef.type, childModel)
            : childModel;
        fields[childName] = _describedBy(childSchemaFieldDef,
            FieldTypeInfo(dartType: dartType, isRequired: isRequired));
      } else if (childSchemaFieldDef != null) {
        final parsed = SchemaGenerator.parseFieldType(
          childSchemaFieldDef.type,
          enumNames: enumNames,
          inputNames: inputNames,
          scalarNames: scalarNames,
          customScalars: customScalars,
        );
        fields[childName] = _describedBy(childSchemaFieldDef,
            hasConditionalDirective ? parsed.optional : parsed);
      } else {
        fields[childName] = FieldTypeInfo(
            dartType: _inferScalarType(childName), isRequired: false);
      }
    }

    _generateFreezedClassWithTypes(
      freezedPatterns: freezedPatterns,
      className: className,
      fields: fields,
      buffer: buffer,
      implementsTypes: implementsTypes,
    );

    return className;
  }

  /// Concrete member type names of a union, or of an interface (the schema
  /// object types implementing it); null if [typeName] is neither.
  static Set<String>? _abstractMembers(
    String? typeName, {
    required Map<String, UnionTypeDefinitionNode> unionTypesByName,
    required Map<String, InterfaceTypeDefinitionNode> interfaceTypesByName,
    required Map<String, ObjectTypeDefinitionNode> schemaObjectTypesByName,
  }) {
    if (typeName == null) return null;
    final union = unionTypesByName[typeName];
    if (union != null) return {for (final m in union.types) m.name.value};
    if (!interfaceTypesByName.containsKey(typeName)) return null;
    return {
      for (final o in schemaObjectTypesByName.values)
        if (o.interfaces.any((i) => i.name.value == typeName)) o.name.value,
    };
  }

  /// True if [selectionSet] narrows to some of [memberNames] via an inline
  /// fragment or fragment spread (`... on Member`, or on another interface).
  static bool _hasTypeConditionedSelections(
    SelectionSetNode selectionSet,
    Map<String, FragmentDefinitionNode> fragmentsByName,
    Set<String> memberNames,
    Set<String> Function(String typeName) possible,
  ) {
    bool narrows(String on) =>
        memberNames.contains(on) || !possible(on).containsAll(memberNames);
    for (final sel in selectionSet.selections) {
      if (sel is InlineFragmentNode) {
        final on = sel.typeCondition?.on.name.value;
        if ((on != null && narrows(on)) ||
            _hasTypeConditionedSelections(
                sel.selectionSet, fragmentsByName, memberNames, possible)) {
          return true;
        }
      } else if (sel is FragmentSpreadNode) {
        final f = fragmentsByName[sel.name.value];
        if (f != null &&
            (narrows(f.typeCondition.on.name.value) ||
                _hasTypeConditionedSelections(
                    f.selectionSet, fragmentsByName, memberNames, possible))) {
          return true;
        }
      }
    }
    return false;
  }

  /// A selection on a union- or interface-typed field
  /// (`blocks { ... on A {..} ... on B {..} }`): emits a sealed [className]
  /// plus one model per selected member, each scoped to that member's own
  /// inline-fragment / fragment-spread fields plus any fields selected on the
  /// abstract type itself (interface common fields). Members not selected
  /// parse to an `Unknown` model carrying just the common fields, rather
  /// than throwing.
  static void _generateAbstractSelectionModel({
    required String abstractName,
    required Set<String> memberNames,
    // The object types a type (abstract or not) stands for.
    required Set<String> Function(String typeName) possible,
    required String className,
    required String baseName,
    required String suffix,
    required SelectionSetNode selectionSet,
    required StringBuffer buffer,
    required Map<String, String> sharedClassNames,
    required Set<String> enumNames,
    required Set<String> inputNames,
    required Set<String> scalarNames,
    required Map<String, String> customScalars,
    required Map<String, ObjectTypeDefinitionNode> schemaObjectTypesByName,
    required Map<String, UnionTypeDefinitionNode> unionTypesByName,
    required Map<String, InterfaceTypeDefinitionNode> interfaceTypesByName,
    required Map<String, FragmentDefinitionNode> fragmentsByName,
    required Map<String, String> fragmentModelCache,
    required Map<String, String> fragmentClassNames,
    required StringBuffer fragmentsBuffer,
    required _ClassNames classNames,
    required bool freezedPatterns,
  }) {
    final isInterface = interfaceTypesByName.containsKey(abstractName);
    final common = <SelectionNode>[];
    final byMember = <String, List<SelectionNode>>{};

    // [types] are the members [selSet] applies to; null for all of them.
    void visit(SelectionSetNode selSet, Set<String>? types,
        List<DirectiveNode> inherited) {
      Set<String>? narrowed(String? on) {
        if (on == null || on == abstractName) return types;
        final onTypes = possible(on);
        // A union has no fields to look the selected ones up in; its members
        // do.
        if (isInterface &&
            !memberNames.contains(on) &&
            onTypes.containsAll(memberNames)) {
          return types;
        }
        return (types ?? memberNames).intersection(onTypes);
      }

      for (final sel in selSet.selections) {
        if (sel is InlineFragmentNode) {
          visit(sel.selectionSet, narrowed(sel.typeCondition?.on.name.value),
              [...inherited, ..._conditionsIn(sel.directives)]);
        } else if (sel is FragmentSpreadNode) {
          final f = fragmentsByName[sel.name.value];
          if (f != null) {
            visit(f.selectionSet, narrowed(f.typeCondition.on.name.value),
                [...inherited, ..._conditionsIn(sel.directives)]);
          }
        } else {
          // Unwrapped from its fragments, so re-wrap to keep their
          // conditions for [_mergeFields].
          final kept = inherited.isEmpty
              ? sel
              : InlineFragmentNode(
                  directives: inherited,
                  selectionSet: SelectionSetNode(selections: [sel]),
                );
          if (types == null) {
            common.add(kept);
          } else {
            for (final member in types) {
              byMember.putIfAbsent(member, () => []).add(kept);
            }
          }
        }
      }
    }

    visit(selectionSet, null, const []);

    String resolve(String base, SelectionSetNode sel, String? type) =>
        _resolveSelectionModel(
          freezedPatterns: freezedPatterns,
          baseName: base,
          selectionSet: sel,
          schemaTypeName: type,
          buffer: buffer,
          sharedClassNames: sharedClassNames,
          enumNames: enumNames,
          inputNames: inputNames,
          scalarNames: scalarNames,
          customScalars: customScalars,
          schemaObjectTypesByName: schemaObjectTypesByName,
          unionTypesByName: unionTypesByName,
          interfaceTypesByName: interfaceTypesByName,
          fragmentsByName: fragmentsByName,
          fragmentModelCache: fragmentModelCache,
          fragmentClassNames: fragmentClassNames,
          fragmentsBuffer: fragmentsBuffer,
          classNames: classNames,
          suffix: suffix,
          implementsTypes: [className],
        );

    final members = <String, String>{};
    for (final member in memberNames.where(byMember.containsKey)) {
      members[member] = resolve(
        '$baseName${member.pascalCase}',
        SelectionSetNode(selections: [...common, ...byMember[member]!]),
        member,
      );
    }

    String? fallback;
    if (members.length < memberNames.length) {
      fallback = resolve(
        '${baseName}Unknown',
        SelectionSetNode(selections: common),
        isInterface ? abstractName : null,
      );
    }

    buffer.writeln(codegen.emitDeclaration(codegen.sealedUnion(
      className: className,
      members: members,
      fallback: fallback,
    )));
  }

  /// Generates the single shared class for a named fragment the first time
  /// it's spread anywhere in the file; every later spread just reuses it.
  static String _getOrGenerateFragmentModel({
    required FragmentDefinitionNode fragmentDef,
    required Set<String> enumNames,
    required Set<String> inputNames,
    required Set<String> scalarNames,
    Map<String, String> customScalars = const {},
    required Map<String, ObjectTypeDefinitionNode> schemaObjectTypesByName,
    required Map<String, UnionTypeDefinitionNode> unionTypesByName,
    required Map<String, InterfaceTypeDefinitionNode> interfaceTypesByName,
    required Map<String, FragmentDefinitionNode> fragmentsByName,
    required Map<String, String> fragmentModelCache,
    required Map<String, String> fragmentClassNames,
    required StringBuffer fragmentsBuffer,
    required _ClassNames classNames,
    required bool freezedPatterns,
  }) {
    final fragmentName = fragmentDef.name.value;
    final cached = fragmentModelCache[fragmentName];
    if (cached != null) return cached;

    final className = '${fragmentName.pascalCase}Fragment';
    // Reserve the name before recursing into the fragment's own fields so a
    // (spec-invalid) self-referential fragment can't recurse forever.
    fragmentModelCache[fragmentName] = className;

    _resolveSelectionModel(
      freezedPatterns: freezedPatterns,
      baseName: fragmentName.pascalCase,
      selectionSet: fragmentDef.selectionSet,
      schemaTypeName: fragmentDef.typeCondition.on.name.value,
      buffer: fragmentsBuffer,
      sharedClassNames: fragmentClassNames,
      enumNames: enumNames,
      inputNames: inputNames,
      scalarNames: scalarNames,
      customScalars: customScalars,
      schemaObjectTypesByName: schemaObjectTypesByName,
      unionTypesByName: unionTypesByName,
      interfaceTypesByName: interfaceTypesByName,
      fragmentsByName: fragmentsByName,
      fragmentModelCache: fragmentModelCache,
      fragmentClassNames: fragmentClassNames,
      fragmentsBuffer: fragmentsBuffer,
      classNames: classNames,
      suffix: 'Fragment',
      fixedName: className,
    );

    return className;
  }

  /// Builds an import for the generated file at [targetPath] (a project-root
  /// relative path, e.g. `lib/graphql/generated/models/models.dart`) from a
  /// file that lives in [fromDir].
  ///
  /// When [packageName] is known and [targetPath] sits under `lib/`, this
  /// returns a stable `package:` import regardless of how deeply nested
  /// [fromDir] is. Otherwise it falls back to a relative import.
  static String _importFor(
      String? packageName, String targetPath, String fromDir) {
    final normalized = targetPath.replaceAll('\\', '/');
    if (packageName != null && normalized.startsWith('lib/')) {
      return 'package:$packageName/${normalized.substring('lib/'.length)}';
    }
    return p.posix
        .normalize(p.relative(targetPath, from: fromDir).replaceAll('\\', '/'));
  }

  /// True if any of [names] appears as a whole-word match in [code].
  /// Used to decide, after generating a file's body, which shared barrel
  /// imports (models.dart / inputs.dart / enums.dart) it actually needs.
  ///
  /// Compiles one alternation regex and runs a single scan over [code],
  /// rather than compiling and scanning once per candidate name — called
  /// once per generated file, so with hundreds of enums/models in a large
  /// schema this turns an O(names) regex compile+scan into one of each.
  static bool _referencesAny(String code, Iterable<String> names) {
    final nonEmpty = names.where((n) => n.isNotEmpty);
    if (nonEmpty.isEmpty) return false;
    final pattern = '\\b(?:${nonEmpty.map(RegExp.escape).join('|')})\\b';
    return RegExp(pattern).hasMatch(code);
  }

  static final _introspection = RegExp(r'\b__(?:schema|type)\b');

  /// [info] documented as [definition] is in the schema, if known.
  static FieldTypeInfo _describedBy(
          FieldDefinitionNode? definition, FieldTypeInfo info) =>
      definition == null
          ? info
          : info.describedBy(definition.description, definition.directives);

  /// Name-based scalar type heuristic — used only when schema is unavailable.
  static String _inferScalarType(String fieldName) {
    if (fieldName == 'id' ||
        fieldName == 'email' ||
        fieldName == 'name' ||
        fieldName == 'title' ||
        fieldName == 'slug' ||
        fieldName == 'token' ||
        fieldName == 'message' ||
        fieldName == 'description' ||
        fieldName == 'url') {
      return 'String';
    }
    if (fieldName == 'age' ||
        fieldName == 'count' ||
        fieldName == 'index' ||
        fieldName == 'total' ||
        fieldName == 'page' ||
        fieldName == 'limit' ||
        fieldName == 'offset' ||
        fieldName == 'size') {
      return 'int';
    }
    if (fieldName == 'price' ||
        fieldName == 'amount' ||
        fieldName == 'rating') {
      return 'double';
    }
    if (fieldName == 'isDone' ||
        fieldName == 'active' ||
        fieldName == 'enabled' ||
        fieldName == 'isActive' ||
        fieldName == 'isVerified' ||
        fieldName == 'isDeleted') {
      return 'bool';
    }
    if (fieldName == 'createdAt' ||
        fieldName == 'updatedAt' ||
        fieldName == 'deletedAt' ||
        fieldName == 'publishedAt' ||
        fieldName == 'expiresAt') {
      return 'DateTime';
    }
    return 'String';
  }
}
