import 'package:gql/ast.dart';
import 'schema_generator.dart' show SchemaField, SchemaGenerator;

/// Finds the fields that need an alias to be selected on an interface or union
/// next to the other members' fields. GraphQL rejects a query in which one
/// response name can have two types, even on different members: `name` can't be
/// `User.name: String!` and `Org.name: String`.
///
/// Decided from the schema alone, whatever is selected, so that selections made
/// in different places agree and can be merged by the server.
class FieldAliases {
  FieldAliases({
    required this.objects,
    required this.unions,
    required this.interfaces,
    this.separator = '_',
  });

  final Map<String, ObjectTypeDefinitionNode> objects;
  final Map<String, UnionTypeDefinitionNode> unions;
  final Map<String, InterfaceTypeDefinitionNode> interfaces;

  /// What stands between the field and the member in an alias. Schema
  /// operations have one of their own ([modelSeparator]): their models look for
  /// it before the plain name, and it is never in the cache, which holds the
  /// parsed models. An alias that operation files share would be, where an old
  /// value could hide a newer one.
  final String separator;

  static const modelSeparator = '__';

  /// Every field given an alias by [apply].
  final applied = <SchemaField>{};

  final _byAbstractType = <String, Set<SchemaField>>{};
  final _canMerge = <(String, String), bool>{};
  final _fieldsByType = <String, Map<String, Set<TypeNode>>?>{};

  /// [selections] of [member], an object type, for use on [abstractType].
  SelectionSetNode apply(
    SelectionSetNode selections,
    String member,
    String abstractType,
  ) {
    final clashing = _byAbstractType[abstractType] ??= _clashing(abstractType);
    if (clashing.isEmpty) return selections;
    return SelectionSetNode(selections: [
      for (final node in selections.selections)
        if (node is FieldNode &&
            clashing.contains((type: member, field: node.name.value)))
          _aliased(node, member)
        else
          node,
    ]);
  }

  FieldNode _aliased(FieldNode node, String member) {
    final field = node.name.value;
    applied.add((type: member, field: field));
    return FieldNode(
      alias: NameNode(value: '$field$separator$member'),
      name: node.name,
      selectionSet: node.selectionSet,
    );
  }

  Set<SchemaField> _clashing(String abstractType) {
    final clashing = <SchemaField>{};
    // Response name -> the types it has so far.
    final types = <String, Set<TypeNode>>{
      for (final field in interfaces[abstractType]?.fields ?? const [])
        field.name.value: {field.type},
    };
    for (final member in _members(abstractType)) {
      for (final field in member.fields) {
        final others = types[field.name.value] ??= {};
        if (others.contains(field.type)) continue;
        if (others.every((other) => _mergeable(other, field.type, {}))) {
          others.add(field.type);
        } else {
          clashing.add((type: member.name.value, field: field.name.value));
        }
      }
    }
    return clashing;
  }

  Iterable<ObjectTypeDefinitionNode> _members(String abstractType) =>
      unions[abstractType]?.types.map((t) => objects[t.name.value]).nonNulls ??
      objects.values
          .where((o) => o.interfaces.any((i) => i.name.value == abstractType));

  /// Whether fields of types [a] and [b] can share a response name, whatever is
  /// selected on them. [assumed] holds the pairs already being compared.
  bool _mergeable(TypeNode a, TypeNode b, Set<(String, String)> assumed) {
    if (a.isNonNull != b.isNonNull) return false;
    if (a is ListTypeNode && b is ListTypeNode) {
      return _mergeable(a.type, b.type, assumed);
    }
    if (a is ListTypeNode || b is ListTypeNode) return false;

    final nameA = SchemaGenerator.unwrapTypeName(a);
    final nameB = SchemaGenerator.unwrapTypeName(b);
    // The same type everywhere: its own clashing fields have aliases already.
    if (nameA == nameB) return true;
    final fieldsA = _fields(nameA), fieldsB = _fields(nameB);
    if (fieldsA == null || fieldsB == null) return false;

    final pair = nameA.compareTo(nameB) < 0 ? (nameA, nameB) : (nameB, nameA);
    if (_canMerge[pair] case final known?) return known;
    if (!assumed.add(pair)) return true;
    final outermost = assumed.length == 1;
    final result = fieldsA.entries.every((field) =>
        fieldsB[field.key]?.every(
            (y) => field.value.every((x) => _mergeable(x, y, assumed))) ??
        true);
    // One `false` makes the whole comparison false, so once it is over and
    // true, so is everything assumed on the way.
    if (!result) {
      _canMerge[pair] = false;
    } else if (outermost) {
      for (final pair in assumed) {
        _canMerge[pair] = true;
      }
    }
    return result;
  }

  /// The types each field a selection on [type] can have, by its name, or null
  /// for a scalar or enum.
  Map<String, Set<TypeNode>>? _fields(String type) =>
      _fieldsByType.putIfAbsent(type, () {
        final object = objects[type];
        final isAbstract =
            unions.containsKey(type) || interfaces.containsKey(type);
        if (object == null && !isAbstract) return null;
        final fields = <String, Set<TypeNode>>{};
        for (final field in [
          ...?object?.fields,
          ...?interfaces[type]?.fields,
          if (isAbstract)
            for (final member in _members(type)) ...member.fields,
        ]) {
          (fields[field.name.value] ??= {}).add(field.type);
        }
        return fields;
      });
}
