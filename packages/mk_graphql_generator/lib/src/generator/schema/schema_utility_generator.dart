import 'package:gql/ast.dart';
import 'package:gql/language.dart';
import 'package:recase/recase.dart';
import '../../parser/graphql_parser.dart';
import '../dart_codegen.dart' as codegen;
import 'field_aliases.dart';
import 'schema_generator.dart';

class SchemaUtilityGenerator {
  static String generateSchemaUtilities({
    required List<ObjectTypeDefinitionNode> objectTypes,
    required Set<String> enumNames,
    required Set<String> inputNames,
    Set<String> scalarNames = const {},
    Map<String, String> customScalars = const {},
    List<UnionTypeDefinitionNode> unionTypes = const [],
    List<InterfaceTypeDefinitionNode> interfaceTypes = const [],
    Map<OperationType, String> roots = ParsedGraphQLDocument.defaultRoots,
    required bool freezedPatterns,
    int maxSelectionDepth = 6,
    // Collects the fields too deep for a selection.
    Set<SchemaField>? omitted,
    // Collects the fields selected under an alias.
    Set<SchemaField>? aliased,
  }) {
    final buffer = StringBuffer();
    final rootNames = roots.values.toSet();
    final usedNames = <String>{};
    final allFields = [
      for (final MapEntry(key: type, value: rootName) in roots.entries)
        for (final root in objectTypes)
          if (root.name.value == rootName)
            for (final field in root.fields)
              // A field returning a root type has nothing to select.
              if (!rootNames
                  .contains(SchemaGenerator.unwrapTypeName(field.type)))
                (
                  field: field,
                  opType: type.name,
                  name: _operationName(field.name.value, type.name, usedNames),
                ),
    ];

    if (allFields.isEmpty) {
      return '';
    }

    final objectTypeMap = {for (final o in objectTypes) o.name.value: o};
    final unionTypeMap = {for (final u in unionTypes) u.name.value: u};
    final interfaceTypeMap = {for (final i in interfaceTypes) i.name.value: i};

    final aliases = FieldAliases(
      objects: objectTypeMap,
      unions: unionTypeMap,
      interfaces: interfaceTypeMap,
      separator: FieldAliases.modelSeparator,
    );

    // Memoizes buildSelectionSetNode's top-level result by return type name
    // across this loop — a CRUD-style schema commonly has several
    // query/mutation fields returning the same object type (e.g. `User`
    // from both `updateUser` and `createUser`), which would otherwise each
    // re-walk that type's whole subtree from scratch. Keyed by the
    // unwrapped type name (buildSelectionSetNode itself resolves `User`,
    // `User!`, and `[User!]!` to the same subtree), scoped to this one
    // generateSchemaUtilities call only.
    final selectionSetMemo = <String, SelectionSetNode?>{};

    final takenNames = {...enumNames, ...inputNames};
    final argsByField = <FieldDefinitionNode, Map<String, FieldTypeInfo>>{};

    // 1. Generate Vars, result wrapper & Req classes for each operation field
    for (final item in allFields) {
      final field = item.field;
      final opType = item.opType;
      final rawName = field.name.value;
      final name = item.name.pascalCase;
      final reqClassName = '${name}Req';
      final varsClassName = '${name}Vars';
      final returnTypeInfo = SchemaGenerator.parseFieldType(field.type,
          enumNames: enumNames,
          inputNames: inputNames,
          scalarNames: scalarNames,
          customScalars: customScalars);
      final wrapperName = _wrapperName(name, takenNames);

      // 1a. Generate Vars Class
      final varFields = <String, FieldTypeInfo>{};
      for (final arg in field.args) {
        varFields[arg.name.value] = SchemaGenerator.parseInputType(
                arg.type, arg.defaultValue,
                enumNames: enumNames,
                inputNames: inputNames,
                scalarNames: scalarNames,
                customScalars: customScalars)
            .describedBy(arg.description, arg.directives);
      }
      argsByField[field] = varFields;
      buffer.writeln(codegen.emitDataClass(
        freezedPatterns: freezedPatterns,
        className: varsClassName,
        fields: varFields,
        includeIfNull: false,
      ));

      // The response data is the object holding the root field, as for a
      // .graphql operation: that lets a null, scalar or list result parse and
      // round-trip the cache, which stores only JSON objects.
      buffer.writeln(codegen.emitDataClass(
        freezedPatterns: freezedPatterns,
        className: wrapperName,
        fields: {rawName: returnTypeInfo},
      ));

      // 1b. Generate Request Class
      final argsStr = field.args
          .map((a) => '\$${a.name.value}: ${_typeToGql(a.type)}')
          .join(', ');
      final callArgsStr = field.args
          .map((a) => '${a.name.value}: \$${a.name.value}')
          .join(', ');

      final returnTypeName = SchemaGenerator.unwrapTypeName(field.type);
      final selSetNode = selectionSetMemo.containsKey(returnTypeName)
          ? selectionSetMemo[returnTypeName]
          : selectionSetMemo[returnTypeName] = buildSelectionSetNode(
              type: field.type,
              objectTypesByName: objectTypeMap,
              unionTypesByName: unionTypeMap,
              interfaceTypesByName: interfaceTypeMap,
              enumNames: enumNames,
              scalarNames: scalarNames,
              customScalars: customScalars,
              rootNames: rootNames,
              maxDepth: maxSelectionDepth,
              omitted: omitted,
              aliases: aliases,
            );
      final selSetStr = selSetNode != null
          ? ' ${printNode(selSetNode).replaceAll(RegExp(r'\s+'), ' ')}'
          : '';
      final docStr =
          '$opType $name${argsStr.isNotEmpty ? "($argsStr)" : ""} { $rawName${callArgsStr.isNotEmpty ? "($callArgsStr)" : ""}$selSetStr }';

      buffer.writeln(codegen.emitDeclaration(codegen.freezedRequestClass(
        freezedPatterns: freezedPatterns,
        reqClassName: reqClassName,
        varsClassName: varsClassName,
        modelClassName: wrapperName,
        docStr: docStr,
        operationName: name,
        parseDataExpr: '$wrapperName.fromJson(json)',
      )));
    }

    aliased?.addAll(aliases.applied);

    // 2. Generate GraphQLClient Extension with Future and Stream methods
    buffer.write(codegen.declarationStart);
    buffer.writeln(
        '/// Auto-generated type-safe Schema Client Extension for GraphQLClient');
    buffer.writeln('extension SchemaGraphQLClientExtension on GraphQLClient {');

    for (final item in allFields) {
      final field = item.field;
      final methodName = codegen.clientMethodName(item.name);
      final opName = item.name.pascalCase;
      final reqClassName = '${opName}Req';
      final varsClassName = '${opName}Vars';
      final returnTypeInfo = SchemaGenerator.parseFieldType(field.type,
          enumNames: enumNames,
          inputNames: inputNames,
          scalarNames: scalarNames,
          customScalars: customScalars);
      final resultType = returnTypeInfo.isRequired
          ? returnTypeInfo.dartType
          : '${returnTypeInfo.dartType}?';

      final emitMethods = item.opType == 'subscription'
          ? codegen.emitSubscriptionMethod
          : codegen.emitOperationMethodTriple;
      buffer.writeln(emitMethods(
        methodName: methodName,
        modelClassName: resultType,
        reqClassName: reqClassName,
        varsClassName: varsClassName,
        args: argsByField[field]!,
        unwrapField: SchemaGenerator.safeIdentifier(field.name.value),
      ));
    }

    buffer.writeln('}');
    buffer.writeln();

    return buffer.toString();
  }

  static bool _isScalarOrEnum(
    String typeName, {
    required Set<String> enumNames,
    Set<String> scalarNames = const {},
    Map<String, String> customScalars = const {},
  }) {
    if (customScalars.containsKey(typeName) ||
        customScalars.containsKey(typeName.pascalCase)) {
      return true;
    }
    switch (typeName) {
      case 'String':
      case 'Int':
      case 'Float':
      case 'Double':
      case 'Boolean':
      case 'ID':
      case 'ObjectID':
      case 'UUID':
      case 'DateTime':
      case 'Date':
      case 'Timestamp':
      case 'URI':
      case 'Url':
      case 'URL':
      case 'BigInt':
      case 'Upload':
      case 'JSON':
      case 'JsonObject':
      case 'JSONObject':
        return true;
    }
    final pascal = typeName.pascalCase;
    if (scalarNames.contains(typeName) || scalarNames.contains(pascal)) {
      return true;
    }
    if (enumNames.contains(pascal) || enumNames.contains(typeName)) {
      return true;
    }
    return false;
  }

  /// Recursively builds an AST [SelectionSetNode] for a schema return type,
  /// skipping fields with required arguments and preventing cycle loops.
  static SelectionSetNode? buildSelectionSetNode({
    required TypeNode type,
    required Map<String, ObjectTypeDefinitionNode> objectTypesByName,
    Map<String, UnionTypeDefinitionNode> unionTypesByName = const {},
    Map<String, InterfaceTypeDefinitionNode> interfaceTypesByName = const {},
    Set<String> enumNames = const {},
    Set<String> inputNames = const {},
    Set<String> scalarNames = const {},
    Map<String, String> customScalars = const {},
    Set<String> rootNames = const {'Query', 'Mutation', 'Subscription'},
    Set<String> ancestors = const {},
    int depth = 0,
    int maxDepth = 6,
    Set<SchemaField>? omitted,
    FieldAliases? aliases,
    // Skips nullable objects.
    bool requiredOnly = false,
  }) {
    aliases ??= FieldAliases(
      objects: objectTypesByName,
      unions: unionTypesByName,
      interfaces: interfaceTypesByName,
    );
    final typeName = SchemaGenerator.unwrapTypeName(type);
    if (_isScalarOrEnum(
      typeName,
      enumNames: enumNames,
      scalarNames: scalarNames,
      customScalars: customScalars,
    )) {
      return null;
    }

    if (ancestors.contains(typeName) || depth >= maxDepth) {
      return null;
    }

    if (objectTypesByName.containsKey(typeName)) {
      if (rootNames.contains(typeName)) return null;
      final objType = objectTypesByName[typeName]!;
      final selections = <SelectionNode>[];
      final nextAncestors = {...ancestors, typeName};

      for (final field in objType.fields) {
        final hasRequiredArg =
            field.args.any((a) => a.type.isNonNull && a.defaultValue == null);
        if (hasRequiredArg) continue;

        final fieldName = field.name.value;
        final fieldTypeName = SchemaGenerator.unwrapTypeName(field.type);

        if (_isScalarOrEnum(
              fieldTypeName,
              enumNames: enumNames,
              scalarNames: scalarNames,
              customScalars: customScalars,
            ) ||
            (!objectTypesByName.containsKey(fieldTypeName) &&
                !unionTypesByName.containsKey(fieldTypeName) &&
                !interfaceTypesByName.containsKey(fieldTypeName))) {
          selections.add(FieldNode(name: NameNode(value: fieldName)));
        } else if (!requiredOnly || field.type.isNonNull) {
          final subSet = buildSelectionSetNode(
            type: field.type,
            objectTypesByName: objectTypesByName,
            unionTypesByName: unionTypesByName,
            interfaceTypesByName: interfaceTypesByName,
            enumNames: enumNames,
            scalarNames: scalarNames,
            customScalars: customScalars,
            ancestors: nextAncestors,
            depth: depth + 1,
            rootNames: rootNames,
            maxDepth: maxDepth,
            omitted: omitted,
            aliases: aliases,
            requiredOnly: requiredOnly,
          );
          if (subSet != null && subSet.selections.isNotEmpty) {
            selections.add(FieldNode(
              name: NameNode(value: fieldName),
              selectionSet: subSet,
            ));
          } else {
            omitted?.add((type: typeName, field: fieldName));
          }
        }
      }

      if (selections.isEmpty) {
        selections.add(FieldNode(name: NameNode(value: '__typename')));
      }

      return SelectionSetNode(selections: selections);
    }

    if (interfaceTypesByName.containsKey(typeName)) {
      final ifaceType = interfaceTypesByName[typeName]!;
      final selections = <SelectionNode>[
        FieldNode(name: NameNode(value: '__typename')),
      ];
      final nextAncestors = {...ancestors, typeName};

      for (final field in ifaceType.fields) {
        final hasRequiredArg =
            field.args.any((a) => a.type.isNonNull && a.defaultValue == null);
        if (hasRequiredArg) continue;

        final fieldName = field.name.value;
        final fieldTypeName = SchemaGenerator.unwrapTypeName(field.type);

        if (_isScalarOrEnum(
              fieldTypeName,
              enumNames: enumNames,
              scalarNames: scalarNames,
              customScalars: customScalars,
            ) ||
            (!objectTypesByName.containsKey(fieldTypeName) &&
                !unionTypesByName.containsKey(fieldTypeName) &&
                !interfaceTypesByName.containsKey(fieldTypeName))) {
          selections.add(FieldNode(name: NameNode(value: fieldName)));
        } else if (!requiredOnly || field.type.isNonNull) {
          final subSet = buildSelectionSetNode(
            type: field.type,
            objectTypesByName: objectTypesByName,
            unionTypesByName: unionTypesByName,
            interfaceTypesByName: interfaceTypesByName,
            enumNames: enumNames,
            scalarNames: scalarNames,
            customScalars: customScalars,
            ancestors: nextAncestors,
            depth: depth + 1,
            rootNames: rootNames,
            maxDepth: maxDepth,
            omitted: omitted,
            aliases: aliases,
            requiredOnly: requiredOnly,
          );
          if (subSet != null && subSet.selections.isNotEmpty) {
            selections.add(FieldNode(
              name: NameNode(value: fieldName),
              selectionSet: subSet,
            ));
          }
        }
      }

      // Implementers' own fields: the sealed model for an interface
      // dispatches on __typename to a per-implementer model.
      for (final impl in objectTypesByName.values
          .where((o) => o.interfaces.any((n) => n.name.value == typeName))) {
        final implSet = buildSelectionSetNode(
          type: NamedTypeNode(name: impl.name),
          objectTypesByName: objectTypesByName,
          unionTypesByName: unionTypesByName,
          interfaceTypesByName: interfaceTypesByName,
          enumNames: enumNames,
          scalarNames: scalarNames,
          customScalars: customScalars,
          ancestors: _forMember(impl.name.value, ancestors, typeName),
          // An inline fragment adds no nesting to the query.
          rootNames: rootNames,
          depth: depth,
          maxDepth: maxDepth,
          omitted: omitted,
          aliases: aliases,
          requiredOnly: requiredOnly || ancestors.contains(impl.name.value),
        );
        if (implSet != null && implSet.selections.isNotEmpty) {
          selections.add(InlineFragmentNode(
            typeCondition:
                TypeConditionNode(on: NamedTypeNode(name: impl.name)),
            selectionSet: aliases.apply(implSet, impl.name.value, typeName),
          ));
        }
      }

      if (selections.isEmpty) {
        selections.add(FieldNode(name: NameNode(value: '__typename')));
      }

      return SelectionSetNode(selections: selections);
    }

    if (unionTypesByName.containsKey(typeName)) {
      final unionType = unionTypesByName[typeName]!;
      final selections = <SelectionNode>[
        FieldNode(name: NameNode(value: '__typename')),
      ];

      for (final member in unionType.types) {
        final memberSet = buildSelectionSetNode(
          type: member,
          objectTypesByName: objectTypesByName,
          unionTypesByName: unionTypesByName,
          interfaceTypesByName: interfaceTypesByName,
          enumNames: enumNames,
          scalarNames: scalarNames,
          customScalars: customScalars,
          ancestors:
              _forMember(member.name.value, {...ancestors, typeName}, typeName),
          rootNames: rootNames,
          depth: depth,
          maxDepth: maxDepth,
          omitted: omitted,
          aliases: aliases,
          requiredOnly: requiredOnly || ancestors.contains(member.name.value),
        );
        if (memberSet != null && memberSet.selections.isNotEmpty) {
          selections.add(InlineFragmentNode(
            typeCondition: TypeConditionNode(
              on: NamedTypeNode(name: NameNode(value: member.name.value)),
            ),
            selectionSet: aliases.apply(memberSet, member.name.value, typeName),
          ));
        }
      }

      return SelectionSetNode(selections: selections);
    }

    return null;
  }

  /// The [ancestors] to select [member] of [abstractType] with. A member that
  /// is one itself is selected again (with `requiredOnly`), or its results would
  /// arrive without the fields its model requires, but not through
  /// [abstractType] a second time.
  static Set<String> _forMember(
    String member,
    Set<String> ancestors,
    String abstractType,
  ) =>
      ancestors.contains(member)
          ? ({...ancestors, abstractType}..remove(member))
          : ancestors;

  /// What the classes and method of a root field are called: its own name,
  /// unless an earlier one has it (`Query.messages` before
  /// `Subscription.messages`).
  static String _operationName(String field, String opType, Set<String> used) {
    if (used.add(field.pascalCase)) return field;
    var candidate = '${field}_$opType';
    for (var i = 2; !used.add(candidate.pascalCase); i++) {
      candidate = '${field}_$opType$i';
    }
    return candidate;
  }

  /// The class holding a root field's result, `{Field}Data` unless an enum or
  /// input already has that name (models end in `Model`, so can't clash).
  static String _wrapperName(String name, Set<String> taken) {
    var candidate = '${name}Data';
    if (taken.contains(candidate)) candidate = '${name}QueryData';
    for (var i = 2; taken.contains(candidate); i++) {
      candidate = '${name}QueryData$i';
    }
    return candidate;
  }

  static String _typeToGql(TypeNode type) {
    String base = '';
    if (type is NamedTypeNode) {
      base = type.name.value;
    } else if (type is ListTypeNode) {
      base = '[${_typeToGql(type.type)}]';
    } else {
      base = 'String';
    }
    return type.isNonNull ? '$base!' : base;
  }
}
