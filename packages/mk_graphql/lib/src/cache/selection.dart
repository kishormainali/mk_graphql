import 'package:gql/ast.dart';

import '../client/composite_request.dart';
import '../core/request.dart';

/// What a document selects on one object. Built on demand, one level at a time:
/// schema-generated documents can be large.
class Selection {
  Selection._(this._sets, this._fragments);

  final List<SelectionSetNode> _sets;
  final Map<String, FragmentDefinitionNode> _fragments;

  static final _cache = Expando<Map<String, Selection?>>('Selection');

  /// The root selection of [request]'s operation. Null if its document can't be
  /// parsed or has no operation of that name, or for a
  /// [CompositeGraphQLRequest], whose data no single operation describes.
  static Selection? of(GraphQLRequest request) {
    if (request is CompositeGraphQLRequest) return null;
    try {
      final document = request.documentNode;
      return (_cache[document] ??= {}).putIfAbsent(request.operationName, () {
        final definitions = document.definitions;
        for (final operation
            in definitions.whereType<OperationDefinitionNode>()) {
          if ((operation.name?.value ?? '') != request.operationName) continue;
          return Selection._(
            [operation.selectionSet],
            {
              for (final f in definitions.whereType<FragmentDefinitionNode>())
                f.name.value: f,
            },
          );
        }
        return null;
      });
    } catch (_) {
      return null;
    }
  }

  /// The selected fields by response key. Fields that several fragments select
  /// are combined into one.
  late final Map<String, SelectedField> fields = _collect();

  /// The field a map of type [typename] read [key] from: the response key, or
  /// the `name__Org: name` alias generated schema operations give a clashing
  /// field, which wins.
  SelectedField? field(String key, Object? typename) {
    final aliased = fields['${key}__$typename'];
    return aliased?.name == key ? aliased : fields[key];
  }

  Map<String, SelectedField> _collect() {
    final names = <String, String>{};
    final subSets = <String, List<SelectionSetNode>>{};
    // An invalid document can spread a fragment inside itself.
    final spread = <String>{};

    // Type conditions are ignored: the client has no schema.
    void walk(SelectionSetNode set) {
      for (final node in set.selections) {
        if (node is FieldNode) {
          final key = (node.alias ?? node.name).value;
          names[key] = node.name.value;
          final sub = node.selectionSet;
          if (sub != null) (subSets[key] ??= []).add(sub);
        } else if (node is InlineFragmentNode) {
          walk(node.selectionSet);
        } else if (node is FragmentSpreadNode) {
          final fragment = _fragments[node.name.value];
          if (fragment != null && spread.add(node.name.value)) {
            walk(fragment.selectionSet);
          }
        }
      }
    }

    _sets.forEach(walk);
    return {
      for (final MapEntry(:key, value: name) in names.entries)
        key: SelectedField._(
          name,
          subSets[key] == null ? null : Selection._(subSets[key]!, _fragments),
        ),
    };
  }
}

class SelectedField {
  SelectedField._(this.name, this.selection);

  /// `title` in `heading: title`.
  final String name;

  /// Null for a field without sub-fields.
  final Selection? selection;
}
