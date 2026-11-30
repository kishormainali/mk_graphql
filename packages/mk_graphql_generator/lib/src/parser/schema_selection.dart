import 'package:gql/ast.dart';

import 'graphql_parser.dart';

const _rootNames = {'Query', 'Mutation', 'Subscription'};

/// The part of a schema that requests, client methods and `{Type}Model`
/// classes are generated for, as chosen by the `schema_operations` option.
///
/// The schema file decides what to write from this, and operation files
/// whether there are models to export, so both must build it the same way.
class SchemaSelection {
  SchemaSelection._({
    required this.objectTypes,
    required this.modelObjects,
    required this.unions,
    required this.interfaces,
    this.unknownFields = const {},
  });

  /// Every object type of the schema, with `Query`, `Mutation` and
  /// `Subscription` holding only the chosen fields.
  final List<ObjectTypeDefinitionNode> objectTypes;

  /// The object types to declare models for.
  final List<ObjectTypeDefinitionNode> modelObjects;

  /// The unions to declare models for.
  final List<UnionTypeDefinitionNode> unions;

  /// The interfaces to declare models for.
  final List<InterfaceTypeDefinitionNode> interfaces;

  /// Chosen names that no root type has a field for.
  final Set<String> unknownFields;

  /// The names of the declared model classes' schema types.
  Iterable<String> get modelTypeNames => [
        for (final o in modelObjects)
          if (!_rootNames.contains(o.name.value)) o.name.value,
        for (final u in unions) u.name.value,
        for (final i in interfaces) i.name.value,
      ];

  /// Selects from [schema]: everything when [fields] is null, otherwise the
  /// root fields named in it and every type their results can reach.
  factory SchemaSelection.of(
    ParsedGraphQLDocument schema,
    Set<String>? fields,
  ) {
    if (fields == null) {
      return SchemaSelection._(
        objectTypes: schema.objectTypes,
        modelObjects: schema.objectTypes,
        unions: schema.unionTypes,
        interfaces: schema.interfaceTypes,
      );
    }

    final objects = {for (final o in schema.objectTypes) o.name.value: o};
    final unions = {for (final u in schema.unionTypes) u.name.value: u};
    final interfaces = {for (final i in schema.interfaceTypes) i.name.value: i};

    final found = <String>{};
    final pending = <String>[];
    final objectTypes = [
      for (final type in schema.objectTypes)
        if (!_rootNames.contains(type.name.value))
          type
        else
          ObjectTypeDefinitionNode(
            name: type.name,
            interfaces: type.interfaces,
            directives: type.directives,
            fields: [
              for (final field in type.fields)
                if (fields.contains(field.name.value)) field,
            ],
          ),
    ];
    for (final root in objectTypes) {
      if (!_rootNames.contains(root.name.value)) continue;
      for (final field in root.fields) {
        found.add(field.name.value);
        pending.add(_namedType(field.type));
      }
    }

    // Follows every field to any depth: a model declares all of its type's
    // fields, and a sealed model dispatches to all of its members.
    final reached = <String>{};
    while (pending.isNotEmpty) {
      final name = pending.removeLast();
      if (_rootNames.contains(name) || !reached.add(name)) continue;
      if (objects[name] case final object?) {
        pending.addAll(object.fields.map((f) => _namedType(f.type)));
      } else if (unions[name] case final union?) {
        pending.addAll(union.types.map((t) => t.name.value));
      } else if (interfaces.containsKey(name)) {
        pending.addAll([
          for (final o in schema.objectTypes)
            if (o.interfaces.any((i) => i.name.value == name)) o.name.value,
        ]);
      }
    }

    return SchemaSelection._(
      objectTypes: objectTypes,
      modelObjects: [
        for (final o in schema.objectTypes)
          if (reached.contains(o.name.value)) o,
      ],
      unions: [
        for (final u in schema.unionTypes)
          if (reached.contains(u.name.value)) u,
      ],
      interfaces: [
        for (final i in schema.interfaceTypes)
          if (reached.contains(i.name.value)) i,
      ],
      unknownFields: fields.difference(found),
    );
  }

  static String _namedType(TypeNode type) => switch (type) {
        ListTypeNode(:final type) => _namedType(type),
        NamedTypeNode(:final name) => name.value,
        _ => throw StateError('Unsupported GraphQL type node: $type'),
      };
}
