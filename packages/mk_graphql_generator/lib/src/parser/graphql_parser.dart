import 'package:gql/ast.dart';
import 'package:gql/language.dart';

class ParsedGraphQLDocument {
  static const defaultRoots = {
    OperationType.query: 'Query',
    OperationType.mutation: 'Mutation',
    OperationType.subscription: 'Subscription',
  };

  final DocumentNode ast;

  /// The name of the type each kind of operation starts from. A listed name
  /// isn't necessarily declared.
  final Map<OperationType, String> roots;
  final List<OperationDefinitionNode> operations;
  final List<FragmentDefinitionNode> fragments;
  final List<ObjectTypeDefinitionNode> objectTypes;
  final List<EnumTypeDefinitionNode> enumTypes;
  final List<InputObjectTypeDefinitionNode> inputTypes;
  final List<UnionTypeDefinitionNode> unionTypes;
  final List<InterfaceTypeDefinitionNode> interfaceTypes;
  final List<ScalarTypeDefinitionNode> scalarTypes;

  ParsedGraphQLDocument({
    required this.ast,
    this.roots = defaultRoots,
    required this.operations,
    required this.fragments,
    required this.objectTypes,
    required this.enumTypes,
    required this.inputTypes,
    required this.unionTypes,
    this.interfaceTypes = const [],
    this.scalarTypes = const [],
  });

  /// Parses [content], with every `extend ...` merged into the definition it
  /// extends when that is in the same document.
  factory ParsedGraphQLDocument.parse(String content) {
    final ast = parseString(content);
    final definitions = ast.definitions;

    // Extended type name -> its extensions, in order.
    final extensions = <String, List<TypeExtensionNode>>{};
    for (final def in definitions.whereType<TypeExtensionNode>()) {
      (extensions[def.name.value] ??= []).add(def);
    }
    Iterable<E> of<E extends TypeExtensionNode>(TypeDefinitionNode def) =>
        (extensions[def.name.value] ?? const []).whereType<E>();

    return ParsedGraphQLDocument(
      ast: ast,
      roots: _roots(definitions),
      operations: definitions.whereType<OperationDefinitionNode>().toList(),
      fragments: definitions.whereType<FragmentDefinitionNode>().toList(),
      scalarTypes: definitions.whereType<ScalarTypeDefinitionNode>().toList(),
      objectTypes: [
        for (final def in definitions.whereType<ObjectTypeDefinitionNode>())
          if (!extensions.containsKey(def.name.value))
            def
          else
            ObjectTypeDefinitionNode(
              name: def.name,
              description: def.description,
              directives: def.directives,
              interfaces: [
                ...def.interfaces,
                for (final e in of<ObjectTypeExtensionNode>(def))
                  ...e.interfaces,
              ],
              fields: [
                ...def.fields,
                for (final e in of<ObjectTypeExtensionNode>(def)) ...e.fields,
              ],
            ),
      ],
      interfaceTypes: [
        for (final def in definitions.whereType<InterfaceTypeDefinitionNode>())
          if (!extensions.containsKey(def.name.value))
            def
          else
            InterfaceTypeDefinitionNode(
              name: def.name,
              description: def.description,
              directives: def.directives,
              interfaces: [
                ...def.interfaces,
                for (final e in of<InterfaceTypeExtensionNode>(def))
                  ...e.interfaces,
              ],
              fields: [
                ...def.fields,
                for (final e in of<InterfaceTypeExtensionNode>(def))
                  ...e.fields,
              ],
            ),
      ],
      enumTypes: [
        for (final def in definitions.whereType<EnumTypeDefinitionNode>())
          if (!extensions.containsKey(def.name.value))
            def
          else
            EnumTypeDefinitionNode(
              name: def.name,
              description: def.description,
              directives: def.directives,
              values: [
                ...def.values,
                for (final e in of<EnumTypeExtensionNode>(def)) ...e.values,
              ],
            ),
      ],
      inputTypes: [
        for (final def
            in definitions.whereType<InputObjectTypeDefinitionNode>())
          if (!extensions.containsKey(def.name.value))
            def
          else
            InputObjectTypeDefinitionNode(
              name: def.name,
              description: def.description,
              directives: [
                ...def.directives,
                for (final e in of<InputObjectTypeExtensionNode>(def))
                  ...e.directives,
              ],
              fields: [
                ...def.fields,
                for (final e in of<InputObjectTypeExtensionNode>(def))
                  ...e.fields,
              ],
            ),
      ],
      unionTypes: [
        for (final def in definitions.whereType<UnionTypeDefinitionNode>())
          if (!extensions.containsKey(def.name.value))
            def
          else
            UnionTypeDefinitionNode(
              name: def.name,
              description: def.description,
              directives: def.directives,
              types: [
                ...def.types,
                for (final e in of<UnionTypeExtensionNode>(def)) ...e.types,
              ],
            ),
      ],
    );
  }

  /// The type each kind of operation starts from: as listed by
  /// `schema { ... }`, or the default names without one.
  static Map<OperationType, String> _roots(List<DefinitionNode> definitions) {
    final listed = {
      for (final def in definitions)
        if (def is SchemaDefinitionNode)
          for (final op in def.operationTypes) op.operation: op.type.name.value,
    };
    return {
      ...listed.isEmpty ? defaultRoots : listed,
      for (final def in definitions)
        if (def is SchemaExtensionNode)
          for (final op in def.operationTypes) op.operation: op.type.name.value,
    };
  }
}
