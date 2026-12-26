import 'package:gql/ast.dart';
import 'package:recase/recase.dart';
import '../dart_codegen.dart' as codegen;

/// Builds an import for a file that lives at
/// `<generatedDir>/<targetSubDir>/<targetFile>`, importing it from a file
/// that lives at `<generatedDir>/<fromSubDir>/...`.
///
/// When [packageName] is known and [generatedDir] sits under `lib/`, this
/// returns a `package:` import (stable regardless of how deeply nested the
/// importing file is). Otherwise it falls back to a relative import between
/// the two sibling subdirectories.
String resolveGeneratedImport({
  required String? packageName,
  required String generatedDir,
  required String targetSubDir,
  required String targetFile,
  required String fromSubDir,
}) {
  final normalizedGeneratedDir = generatedDir.replaceAll('\\', '/');
  if (packageName != null && normalizedGeneratedDir.startsWith('lib/')) {
    final packageRelativeDir = normalizedGeneratedDir.substring('lib/'.length);
    return 'package:$packageName/$packageRelativeDir/$targetSubDir/$targetFile';
  }
  if (targetSubDir == fromSubDir) return targetFile;
  return '../$targetSubDir/$targetFile';
}

class FieldTypeInfo {
  final String dartType;
  final bool isRequired;
  final String? defaultValue;

  /// Whether a request may set this to an explicit null.
  final bool acceptsNull;

  /// Whether this is an input object, or a list of them.
  final bool isInputObject;

  /// The schema's description of the field.
  final String? description;

  /// Why the schema deprecates the field; null if it doesn't.
  final String? deprecationReason;

  /// Whether a response may hold this under its alias; see `FieldAliases`.
  final bool hasAlias;

  const FieldTypeInfo({
    required this.dartType,
    required this.isRequired,
    this.defaultValue,
    this.acceptsNull = false,
    this.isInputObject = false,
    this.description,
    this.deprecationReason,
    this.hasAlias = false,
  });

  /// This, documented as the schema documents the field or argument.
  FieldTypeInfo describedBy(
    StringValueNode? description,
    List<DirectiveNode> directives,
  ) =>
      FieldTypeInfo(
        dartType: dartType,
        isRequired: isRequired,
        defaultValue: defaultValue,
        acceptsNull: acceptsNull,
        isInputObject: isInputObject,
        description: description?.value,
        deprecationReason: SchemaGenerator.deprecationReason(directives),
      );

  /// This, but possibly absent from the response.
  FieldTypeInfo get optional => FieldTypeInfo(
        dartType: dartType,
        isRequired: false,
        description: description,
        deprecationReason: deprecationReason,
      );

  FieldTypeInfo get readByAlias => FieldTypeInfo(
        dartType: dartType,
        isRequired: isRequired,
        description: description,
        deprecationReason: deprecationReason,
        hasAlias: true,
      );
}

/// A field of an object type, by their names in the schema.
typedef SchemaField = ({String type, String field});

class SchemaGenerator {
  /// Every schema enum, declared inline in one `enums/enums.dart` — not one
  /// file per enum plus a barrel of exports. This keeps the schema file's
  /// declared build_runner outputs fixed regardless of how many enums the
  /// schema defines; see
  /// docs/superpowers/specs/2026-09-25-generator-barrel-file-merge-design.md.
  /// Enums need no `part` directive — `@JsonEnum()`/`@JsonValue(...)` are
  /// consumed at runtime by json_annotation and by *other* classes'
  /// generated `.g.dart`, never by a companion file of their own.
  static Map<String, String> generateEnums(List<EnumTypeDefinitionNode> enums) {
    if (enums.isEmpty) return const {};

    final buffer = StringBuffer();
    buffer.writeln('// GENERATED CODE - DO NOT MODIFY BY HAND');
    buffer.writeln('// ignore_for_file: type=lint');
    buffer.writeln(
        "import 'package:freezed_annotation/freezed_annotation.dart';");
    buffer.writeln();

    for (final enumDef in enums) {
      // e.g. ADMIN_USER (wire) -> adminUser (Dart)
      final names = _uniqueNames(
        [for (final val in enumDef.values) val.name.value],
        _toDartEnumValue,
      );
      buffer.writeln(codegen.emitDeclaration(codegen.jsonEnum(
        name: enumDef.name.value.pascalCase,
        description: enumDef.description?.value,
        values: [
          for (final val in enumDef.values)
            (
              wire: val.name.value,
              name: names[val.name.value]!,
              description: val.description?.value,
              deprecationReason: deprecationReason(val.directives),
            ),
        ],
      )));
    }

    return {'enums/enums.dart': buffer.toString()};
  }

  /// Every schema input type, declared inline in one `inputs/inputs.dart`
  /// with a single shared `part 'inputs.freezed.dart'; part 'inputs.g.dart';`
  /// pair — not one file per input plus a barrel of exports. Same rationale
  /// as [generateEnums]. An input referencing another input type needs no
  /// import at all now — both live in this same file — unlike an input
  /// referencing an enum, which is still a genuine cross-file (cross-
  /// category) reference to `enums/enums.dart`.
  static Map<String, String> generateInputs(
    List<InputObjectTypeDefinitionNode> inputs,
    Set<String> enumNames,
    Set<String> inputNames, {
    Set<String> scalarNames = const {},
    Map<String, String> customScalars = const {},
    String? packageName,
    String generatedDir = '',
    required bool freezedPatterns,
  }) {
    if (inputs.isEmpty) return const {};

    var needsEnumImport = false;
    var needsUpload = false;
    final classBuffers = <StringBuffer>[];

    for (final inputDef in inputs) {
      final name = inputDef.name.value.pascalCase;
      final classBuffer = StringBuffer();

      final fields = <String, FieldTypeInfo>{};
      for (final field in inputDef.fields) {
        final rawFieldName = field.name.value;
        final typeInfo = parseInputType(field.type, field.defaultValue,
                enumNames: enumNames,
                inputNames: inputNames,
                scalarNames: scalarNames,
                customScalars: customScalars)
            .describedBy(field.description, field.directives);
        fields[rawFieldName] = typeInfo;
        final baseType = unwrapDartType(typeInfo.dartType);
        if (enumNames.contains(baseType)) needsEnumImport = true;
        if (baseType == uploadType) needsUpload = true;
      }

      _generateFreezedClass(
          freezedPatterns: freezedPatterns,
          className: name,
          fields: fields,
          buffer: classBuffer,
          isInput: true,
          isOneOf: inputDef.directives.any((d) => d.name.value == 'oneOf'),
          description: inputDef.description?.value);
      classBuffers.add(classBuffer);
    }

    final buffer = StringBuffer();
    buffer.writeln('// GENERATED CODE - DO NOT MODIFY BY HAND');
    buffer.writeln(codegen.ignoresFor(classBuffers.join()));
    buffer.writeln(
        "import 'package:freezed_annotation/freezed_annotation.dart';");
    if (needsEnumImport) {
      buffer.writeln("import '${resolveGeneratedImport(
        packageName: packageName,
        generatedDir: generatedDir,
        targetSubDir: 'enums',
        targetFile: 'enums.dart',
        fromSubDir: 'inputs',
      )}';");
    }
    if (needsUpload) {
      buffer.writeln(
          "import 'package:mk_graphql/mk_graphql.dart' show $uploadType;");
    }
    buffer.writeln();
    buffer.writeln("part 'inputs.freezed.dart';");
    buffer.writeln("part 'inputs.g.dart';");
    buffer.writeln();
    for (final classBuffer in classBuffers) {
      buffer.write(classBuffer);
    }
    if (needsUpload) buffer.writeln(codegen.uploadConverter);

    return {'inputs/inputs.dart': buffer.toString()};
  }

  /// Every non-root (`Query`/`Mutation`/`Subscription` excluded) schema
  /// object type, declared inline in one `models/models.dart` with a single
  /// shared `part 'models.freezed.dart'; part 'models.g.dart';` pair — not
  /// one file per type plus a barrel of exports. Same rationale as
  /// [generateEnums]. A model referencing another model type — including
  /// itself, e.g. `type User { friend: User }` — needs no import at all
  /// now: every model lives in this same file, so the old
  /// `baseType != className` self-reference guard (and the whole
  /// models.dart-importing-itself case it guarded against) no longer
  /// applies to anything and is removed rather than kept as dead code.
  static Map<String, String> generateObjectTypes(
    List<ObjectTypeDefinitionNode> objects,
    Set<String> enumNames,
    Set<String> inputNames, {
    Set<String> scalarNames = const {},
    Map<String, String> customScalars = const {},
    String? packageName,
    String generatedDir = '',
    List<UnionTypeDefinitionNode> unions = const [],
    List<InterfaceTypeDefinitionNode> interfaces = const [],
    // Root types get no model: they are read through operations.
    Set<String> rootNames = const {'Query', 'Mutation', 'Subscription'},
    // Fields some schema operation leaves out.
    Set<SchemaField> omitted = const {},
    // Fields some schema operation selects under an alias.
    Set<SchemaField> aliased = const {},
    required bool freezedPatterns,
  }) {
    // Abstract type name -> concrete member type names. An interface's
    // members are the object types declaring `implements` it.
    final abstractMembers = <String, List<String>>{
      for (final u in unions)
        u.name.value: [
          for (final m in u.types)
            if (!rootNames.contains(m.name.value)) m.name.value,
        ],
      for (final i in interfaces)
        i.name.value: [
          for (final o in objects)
            if (!rootNames.contains(o.name.value) &&
                o.interfaces.any((n) => n.name.value == i.name.value))
              o.name.value,
        ],
    };
    final unionsByMember = <String, List<String>>{};
    abstractMembers.forEach((abstractName, members) {
      for (final m in members) {
        unionsByMember
            .putIfAbsent(m, () => [])
            .add('${abstractName.pascalCase}Model');
      }
    });
    final filtered =
        objects.where((o) => !rootNames.contains(o.name.value)).toList();
    if (filtered.isEmpty && abstractMembers.isEmpty) return const {};

    var needsEnumImport = false;
    var needsInputImport = false;
    final cycles = _cycles({
      for (final o in filtered)
        o.name.value: [for (final f in o.fields) unwrapTypeName(f.type)],
      ...abstractMembers,
    });
    final classBuffers = <StringBuffer>[];

    for (final obj in filtered) {
      final rawName = obj.name.value;
      final className = '${rawName.pascalCase}Model';
      final classBuffer = StringBuffer();

      final fields = <String, FieldTypeInfo>{};
      for (final field in obj.fields) {
        final fieldType = unwrapTypeName(field.type);
        if (rootNames.contains(fieldType)) continue;
        final parsed = parseFieldType(field.type,
                enumNames: enumNames,
                inputNames: inputNames,
                scalarNames: scalarNames,
                customScalars: customScalars)
            .describedBy(field.description, field.directives);
        final schemaField = (type: rawName, field: field.name.value);
        // Left out by a schema operation (it would need an argument, go round
        // in circles or go too deep), so the response may lack it.
        final typeInfo =
            field.args.any((a) => a.type.isNonNull && a.defaultValue == null) ||
                    (cycles[rawName] ?? const {}).contains(fieldType) ||
                    omitted.contains(schemaField)
                ? parsed.optional
                : parsed;
        fields[field.name.value] =
            aliased.contains(schemaField) ? typeInfo.readByAlias : typeInfo;
        final baseType = unwrapDartType(typeInfo.dartType);
        if (enumNames.contains(baseType)) needsEnumImport = true;
        if (inputNames.contains(baseType)) needsInputImport = true;
      }

      _generateFreezedClass(
          freezedPatterns: freezedPatterns,
          className: className,
          fields: fields,
          buffer: classBuffer,
          description: obj.description?.value,
          implementsTypes: unionsByMember[rawName] ?? const []);
      classBuffers.add(classBuffer);
    }

    final buffer = StringBuffer();
    buffer.writeln('// GENERATED CODE - DO NOT MODIFY BY HAND');
    buffer.writeln('// ignore_for_file: type=lint');
    buffer.writeln(
        "import 'package:freezed_annotation/freezed_annotation.dart';");
    if (needsEnumImport) {
      buffer.writeln("import '${resolveGeneratedImport(
        packageName: packageName,
        generatedDir: generatedDir,
        targetSubDir: 'enums',
        targetFile: 'enums.dart',
        fromSubDir: 'models',
      )}';");
    }
    if (needsInputImport) {
      buffer.writeln("import '${resolveGeneratedImport(
        packageName: packageName,
        generatedDir: generatedDir,
        targetSubDir: 'inputs',
        targetFile: 'inputs.dart',
        fromSubDir: 'models',
      )}';");
    }
    buffer.writeln();
    buffer.writeln("part 'models.freezed.dart';");
    buffer.writeln("part 'models.g.dart';");
    buffer.writeln();
    abstractMembers.forEach((abstractName, members) {
      buffer.writeln(codegen.emitDeclaration(codegen.sealedUnion(
        className: '${abstractName.pascalCase}Model',
        members: {for (final m in members) m: '${m.pascalCase}Model'},
      )));
    });
    for (final classBuffer in classBuffers) {
      buffer.write(classBuffer);
    }
    if (aliased.isNotEmpty) buffer.writeln(codegen.aliasReader);

    return {'models/models.dart': buffer.toString()};
  }

  static FieldTypeInfo parseFieldType(
    TypeNode type, {
    required Set<String> enumNames,
    required Set<String> inputNames,
    required Set<String> scalarNames,
    Map<String, String> customScalars = const {},
  }) {
    final isRequired = type.isNonNull;
    final innerType = _formatTypeNode(type,
        enumNames: enumNames,
        inputNames: inputNames,
        scalarNames: scalarNames,
        customScalars: customScalars);
    return FieldTypeInfo(dartType: innerType, isRequired: isRequired);
  }

  /// The type of an argument, variable or input field, which is optional when
  /// it has a [defaultValue] — even one with no Dart equivalent (a date or an
  /// input object): left out of the request, the server applies it.
  static FieldTypeInfo parseInputType(
    TypeNode type,
    ValueNode? defaultValue, {
    required Set<String> enumNames,
    required Set<String> inputNames,
    required Set<String> scalarNames,
    Map<String, String> customScalars = const {},
  }) {
    final dartType = _formatTypeNode(type,
        enumNames: enumNames,
        inputNames: inputNames,
        scalarNames: scalarNames,
        customScalars: customScalars);
    return FieldTypeInfo(
      dartType: dartType,
      isRequired: type.isNonNull && defaultValue == null,
      defaultValue: defaultValue == null || defaultValue is NullValueNode
          ? null
          : _constant(defaultValue, dartType, enumNames),
      acceptsNull: !type.isNonNull,
      isInputObject: inputNames.contains(unwrapDartType(dartType)),
    );
  }

  /// The reason given by `@deprecated` among [directives], if any.
  static String? deprecationReason(List<DirectiveNode> directives) {
    for (final directive in directives) {
      if (directive.name.value != 'deprecated') continue;
      for (final argument in directive.arguments) {
        if (argument.value case StringValueNode(:final value)
            when argument.name.value == 'reason') {
          return value;
        }
      }
      return 'No longer supported';
    }
    return null;
  }

  /// For each type, the types it refers to that lead back to it.
  static Map<String, Set<String>> _cycles(Map<String, List<String>> graph) {
    // Tarjan's algorithm: types on a common cycle share a component.
    final index = <String, int>{};
    final low = <String, int>{};
    final stack = <String>[];
    final component = <String, int>{};
    void visit(String node) {
      index[node] = low[node] = index.length;
      stack.add(node);
      for (final next in graph[node]!) {
        if (!graph.containsKey(next)) continue;
        if (!index.containsKey(next)) visit(next);
        if (!component.containsKey(next) && low[next]! < low[node]!) {
          low[node] = low[next]!;
        }
      }
      if (low[node] != index[node]) return;
      String member;
      do {
        member = stack.removeLast();
        component[member] = index[node]!;
      } while (member != node);
    }

    for (final node in graph.keys) {
      if (!index.containsKey(node)) visit(node);
    }
    return {
      for (final MapEntry(key: node, value: next) in graph.entries)
        node: {
          for (final n in next)
            if (component[n] == component[node]) n,
        },
    };
  }

  static String _formatTypeNode(
    TypeNode type, {
    required Set<String> enumNames,
    required Set<String> inputNames,
    required Set<String> scalarNames,
    Map<String, String> customScalars = const {},
  }) {
    if (type is NamedTypeNode) {
      return formatNamedType(type.name.value,
          enumNames: enumNames,
          inputNames: inputNames,
          scalarNames: scalarNames,
          customScalars: customScalars);
    } else if (type is ListTypeNode) {
      final elementType = type.type;
      final inner = _formatTypeNode(elementType,
          enumNames: enumNames,
          inputNames: inputNames,
          scalarNames: scalarNames,
          customScalars: customScalars);
      return 'List<$inner${elementType.isNonNull ? '' : '?'}>';
    }
    return 'dynamic';
  }

  /// Public — also used by [GeneratorOrchestrator] for schema-aware type resolution.
  static String formatNamedType(
    String rawName, {
    required Set<String> enumNames,
    required Set<String> inputNames,
    required Set<String> scalarNames,
    Map<String, String> customScalars = const {},
  }) {
    final custom = customScalars[rawName] ?? customScalars[rawName.pascalCase];
    if (custom != null) {
      // The same class, under the name mk_graphql exports it.
      return custom == 'MultipartFile' ? uploadType : custom;
    }

    switch (rawName) {
      case 'String':
      case 'ID':
      case 'ObjectID':
      case 'UUID':
        return 'String';
      case 'Int':
        return 'int';
      case 'Float':
      case 'Double':
        return 'double';
      case 'Boolean':
        return 'bool';
      case 'DateTime':
      case 'Date':
      case 'Timestamp':
        return 'DateTime';
      case 'URI':
      case 'Url':
      case 'URL':
        return 'Uri';
      case 'BigInt':
        return 'BigInt';
      case 'Upload':
        return uploadType;
      case 'JSON':
      case 'JsonObject':
      case 'JSONObject':
        return 'Map<String, dynamic>';
      default:
        final pascal = rawName.pascalCase;
        if (scalarNames.contains(rawName) || scalarNames.contains(pascal)) {
          return 'String';
        }
        if (enumNames.contains(pascal) ||
            inputNames.contains(pascal) ||
            pascal.endsWith('Input') ||
            _isPrimitive(pascal)) {
          return pascal;
        }
        return '${pascal}Model';
    }
  }

  /// The Dart type of an uploaded file (a dio `MultipartFile`).
  static const uploadType = 'Upload';

  /// Unwraps NonNull and List wrappers to get the base named type (e.g. `[User!]!` → `'User'`).
  static String unwrapTypeName(TypeNode type) {
    if (type is NamedTypeNode) return type.name.value;
    if (type is ListTypeNode) return unwrapTypeName(type.type);
    return 'dynamic';
  }

  /// Returns true if the outermost (after stripping NonNull) type node is a list.
  static bool isListType(TypeNode type) => type is ListTypeNode;

  /// Reserved words, built-ins, and contextual keywords Dart's scanner
  /// recognizes, plus `dart:core` type names that are just as unsafe as a
  /// field name (e.g. `final double double;` shadows the *type* `double`
  /// for the rest of the enclosing class). Lower-cased to match against
  /// `name.camelCase`, which always lowercases the first letter — so e.g.
  /// `Function`/`String`/`List` here are the lower-cased forms `function`/
  /// `string`/`list`.
  static const _dartKeywords = {
    // Reserved words, built-ins, and contextual keywords
    'abstract',
    'as',
    'assert',
    'async',
    'augment',
    'await',
    'base',
    'break',
    'case',
    'catch',
    'class',
    'const',
    'continue',
    'covariant',
    'default',
    'deferred',
    'do',
    'dynamic',
    'else',
    'enum',
    'export',
    'extends',
    'extension',
    'external',
    'factory',
    'false',
    'final',
    'finally',
    'for',
    'function',
    'get',
    'hide',
    'if',
    'implements',
    'import',
    'in',
    'interface',
    'is',
    'late',
    'library',
    'mixin',
    'new',
    'null',
    'on',
    'operator',
    'part',
    'required',
    'rethrow',
    'return',
    'sealed',
    'set',
    'show',
    'static',
    'super',
    'switch',
    'sync',
    'this',
    'throw',
    'true',
    'try',
    'typedef',
    'var',
    'void',
    'when',
    'while',
    'with',
    'yield',

    // Core Data Types
    'bigInt',
    'bool',
    'double',
    'int',
    'list',
    'map',
    'never',
    'num',
    'object',
    'record',
    'runes',
    'string',
    'symbol',
  };

  /// Members every generated class has, which a field would clash with.
  static const _classMembers = {
    'copyWith',
    'explicitNulls',
    'hashCode',
    'noSuchMethod',
    'runtimeType',
    'toJson',
    'toString',
  };

  static String safeIdentifier(String name) {
    final camel = name.camelCase;
    return _dartKeywords.contains(camel) ||
            _classMembers.contains(camel) ||
            // `_1080p`, `_`: not identifiers without the underscore.
            !camel.startsWith(RegExp('[a-zA-Z]'))
        ? 'g${camel.pascalCase}'
        : camel;
  }

  /// The Dart identifier for each of [rawNames], which become members of one
  /// class. Names differing only in case or underscores (`id`, `_id`) are
  /// numbered (`id`, `id2`); one already spelled as in Dart keeps its name.
  static Map<String, String> identifiers(Iterable<String> rawNames) =>
      _uniqueNames(rawNames, safeIdentifier);

  static Map<String, String> _uniqueNames(
    Iterable<String> rawNames,
    String Function(String) convert,
  ) {
    final names = {for (final raw in rawNames) raw: convert(raw)};
    if (names.values.toSet().length == names.length) return names;
    final taken = {
      for (final MapEntry(key: raw, value: name) in names.entries)
        if (raw == name) name,
    };
    names.updateAll((raw, name) {
      if (raw == name || taken.add(name)) return name;
      var i = 2;
      while (!taken.add('$name$i')) {
        i++;
      }
      return '$name$i';
    });
    return names;
  }

  /// Converts a SCREAMING_SNAKE_CASE GraphQL enum value to a Dart camelCase identifier.
  /// e.g. `ADMIN_USER` → `adminUser`, `ADMIN` → `admin`.
  /// Also escapes the members of every Dart enum and those [codegen.jsonEnum]
  /// adds (`g` prefix, like keywords).
  static String _toDartEnumValue(String wireValue) {
    final id = safeIdentifier(wireValue);
    return const {'index', 'values', 'value', 'fromString'}.contains(id)
        ? 'g${id.pascalCase}'
        : id;
  }

  /// [node] as a constant of [dartType], or null if it has no such form.
  static String? _constant(
    ValueNode node,
    String dartType,
    Set<String> enumNames,
  ) {
    if (node is NullValueNode) return 'null';
    final type = dartType.endsWith('?')
        ? dartType.substring(0, dartType.length - 1)
        : dartType;
    if (type.startsWith('List<')) {
      final element = type.substring(5, type.length - 1);
      final items = [
        // GraphQL reads a single value as a list of one.
        for (final value in node is ListValueNode ? node.values : [node])
          _constant(value, element, enumNames),
      ];
      return items.contains(null) ? null : 'const [${items.join(', ')}]';
    }
    return switch ((type, node)) {
      ('String', StringValueNode(:final value)) => codegen.stringLiteral(value),
      // An ID may be written as a number.
      ('String', IntValueNode(:final value)) => "'$value'",
      ('int' || 'double' || 'num', IntValueNode(:final value)) => value,
      ('double' || 'num', FloatValueNode(:final value)) => value,
      ('bool', BooleanValueNode(:final value)) => '$value',
      // shortcut: ignores the numbering of values that differ only in case or
      // underscores; pass the enum definitions in if a schema needs it.
      (_, EnumValueNode(:final name)) when enumNames.contains(type) =>
        '$type.${_toDartEnumValue(name.value)}',
      _ => null,
    };
  }

  // Input objects are sent to the server, so an unset optional field must be
  // omitted from toJson() rather than sent as explicit `null` — some servers
  // treat the two differently (e.g. an omitted filter field is ignored, an
  // explicit `field: null` can exclude matches). Response Model classes have
  // no such concern, so they default to serializing `null` explicitly.
  static void _generateFreezedClass({
    required String className,
    required Map<String, FieldTypeInfo> fields,
    required StringBuffer buffer,
    bool isInput = false,
    bool isOneOf = false,
    String? description,
    List<String> implementsTypes = const [],
    required bool freezedPatterns,
  }) {
    buffer.writeln(codegen.emitDataClass(
      freezedPatterns: freezedPatterns,
      className: className,
      fields: fields,
      includeIfNull: !isInput,
      isOneOf: isOneOf,
      description: description,
      implementsTypes: implementsTypes,
    ));
  }

  /// Strips `List<...>` wrappers and `?` markers to get the base type name,
  /// e.g. `List<List<UserRole?>?>` → `UserRole`.
  static String unwrapDartType(String dartType) {
    var t = dartType;
    while (true) {
      if (t.endsWith('?')) {
        t = t.substring(0, t.length - 1);
      } else if (t.startsWith('List<') && t.endsWith('>')) {
        t = t.substring(5, t.length - 1);
      } else {
        return t;
      }
    }
  }

  static bool _isPrimitive(String type) {
    return type == 'String' ||
        type == 'int' ||
        type == 'double' ||
        type == 'bool' ||
        type == 'DateTime' ||
        type == 'Map<String, dynamic>' ||
        type == 'dynamic';
  }
}
