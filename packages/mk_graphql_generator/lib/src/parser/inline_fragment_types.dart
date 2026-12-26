import 'package:gql/ast.dart';

/// Rewrites inline fragments that have no type condition
/// (`... @include(if: $x) { }`), which GraphQL allows but `package:gql`'s
/// printer — used here and by the client when sending — cannot print.
///
/// Each gets the type it already applies to, its enclosing type
/// (`... on User @include(if: $x) { }`), which means the same. When that type
/// is unknown (no schema), one without directives is merged into its parent;
/// one with directives throws a [FormatException].
class InlineFragmentTypes {
  InlineFragmentTypes({
    required this.objectTypes,
    required this.interfaceTypes,
    required this.roots,
  });

  final Map<String, ObjectTypeDefinitionNode> objectTypes;
  final Map<String, InterfaceTypeDefinitionNode> interfaceTypes;
  final Map<OperationType, String> roots;

  OperationDefinitionNode operation(OperationDefinitionNode node) {
    final root = roots[node.type];
    return OperationDefinitionNode(
      type: node.type,
      // The request names its operation, so the document must too.
      name: node.name ?? const NameNode(value: 'AnonymousOperation'),
      variableDefinitions: node.variableDefinitions,
      directives: node.directives,
      selectionSet: _set(
        node.selectionSet,
        objectTypes.containsKey(root) ? root : null,
      ),
    );
  }

  FragmentDefinitionNode fragment(FragmentDefinitionNode node) =>
      FragmentDefinitionNode(
        name: node.name,
        typeCondition: node.typeCondition,
        directives: node.directives,
        selectionSet: _set(node.selectionSet, node.typeCondition.on.name.value),
      );

  /// [set], selected on [type] (null when unknown).
  SelectionSetNode _set(SelectionSetNode set, String? type) {
    final selections = <SelectionNode>[];
    for (final selection in set.selections) {
      if (selection is FieldNode) {
        final child = selection.selectionSet;
        selections.add(child == null
            ? selection
            : FieldNode(
                name: selection.name,
                alias: selection.alias,
                arguments: selection.arguments,
                directives: selection.directives,
                selectionSet:
                    _set(child, _fieldType(type, selection.name.value)),
              ));
      } else if (selection is InlineFragmentNode) {
        final on = selection.typeCondition?.on.name.value ?? type;
        final inner = _set(selection.selectionSet, on);
        if (on != null) {
          selections.add(InlineFragmentNode(
            typeCondition: selection.typeCondition ??
                TypeConditionNode(on: NamedTypeNode(name: NameNode(value: on))),
            directives: selection.directives,
            selectionSet: inner,
          ));
        } else if (selection.directives.isEmpty) {
          selections.addAll(inner.selections);
        } else {
          throw const FormatException(
            'An inline fragment with directives but no type condition can '
            'only be generated when the schema is available to determine its '
            'type. Add the condition (... on TypeName) or configure a schema.',
          );
        }
      } else {
        selections.add(selection);
      }
    }
    return SelectionSetNode(selections: selections);
  }

  String? _fieldType(String? parent, String field) {
    if (parent == null) return null;
    final fields =
        objectTypes[parent]?.fields ?? interfaceTypes[parent]?.fields;
    if (fields == null) return null;
    for (final definition in fields) {
      if (definition.name.value == field) {
        var type = definition.type;
        while (type is ListTypeNode) {
          type = type.type;
        }
        return (type as NamedTypeNode).name.value;
      }
    }
    return null;
  }
}
