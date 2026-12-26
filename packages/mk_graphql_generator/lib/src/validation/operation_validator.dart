import 'package:gql/ast.dart';

/// One problem found in an operations document.
class ValidationIssue {
  const ValidationIssue(this.message, {this.line, this.column});

  final String message;

  /// 1-based position of the offending node, when the parser recorded one.
  final int? line;
  final int? column;

  @override
  String toString() =>
      line == null ? message : '$line:${column ?? 1}: $message';
}

/// What the build does when [validateOperations] finds a problem.
enum ValidationMode {
  /// Log each issue as an error; the file's outputs are not generated.
  error,

  /// Log each issue as a warning and generate anyway.
  warn,

  /// Skip validation.
  off,
}

/// Reports [issues] found in [path] through [onError] (error mode) or
/// [onWarning] (warn mode), one line each as `path:line:col: message`.
/// Returns whether generation for the file should stop.
bool reportValidation({
  required String path,
  required List<ValidationIssue> issues,
  required ValidationMode mode,
  required void Function(String) onError,
  required void Function(String) onWarning,
}) {
  if (issues.isEmpty || mode == ValidationMode.off) return false;
  final log = mode == ValidationMode.error ? onError : onWarning;
  for (final issue in issues) {
    log('$path:$issue');
  }
  return mode == ValidationMode.error;
}

/// Checks [document]'s operations and fragments against [schema], the way a
/// GraphQL server would reject them: unknown fields, arguments, variable and
/// fragment types, a missing required argument, a field selected on a union.
///
/// Types declared in [document] itself count as part of the schema (the
/// generator lets feature files declare enums/inputs), as do `extend type`
/// blocks and a `schema { query: Root }` definition. [customScalars] are
/// scalar names configured in `build.yaml` that the SDL may not declare.
///
/// Returns every issue found, not only the first. An object-typed field with
/// no selection set is allowed — the generator synthesizes one.
List<ValidationIssue> validateOperations({
  required DocumentNode document,
  required DocumentNode schema,
  Set<String> customScalars = const {},
}) =>
    _Validator(document, schema, customScalars).run();

enum _Kind { object, interface, union, enumeration, input, scalar }

class _TypeInfo {
  _TypeInfo(this.kind);
  final _Kind kind;
  final Map<String, FieldDefinitionNode> fields = {};
}

class _Validator {
  _Validator(this._document, DocumentNode schema, Set<String> customScalars) {
    for (final scalar in [..._builtInScalars, ...customScalars]) {
      _types[scalar] = _TypeInfo(_Kind.scalar);
    }
    _collect(schema);
    _collect(_document);
    for (final def in _document.definitions) {
      if (def is FragmentDefinitionNode) _fragments.add(def.name.value);
    }
  }

  static const _builtInScalars = ['Int', 'Float', 'String', 'Boolean', 'ID'];

  final DocumentNode _document;
  final Map<String, _TypeInfo> _types = {};
  final Map<OperationType, String> _roots = {};
  final Set<String> _fragments = {};
  final List<ValidationIssue> _issues = [];

  List<ValidationIssue> run() {
    _applyDefaultRoots();
    for (final def in _document.definitions) {
      if (def is OperationDefinitionNode) _operation(def);
      if (def is FragmentDefinitionNode) _fragment(def);
    }
    return _issues;
  }

  // -------------------------------------------------------------------------
  // Schema collection
  // -------------------------------------------------------------------------

  void _collect(DocumentNode doc) {
    for (final def in doc.definitions) {
      if (def is ObjectTypeDefinitionNode) {
        _declare(def.name, _Kind.object, def.fields);
      } else if (def is ObjectTypeExtensionNode) {
        _declare(def.name, _Kind.object, def.fields);
      } else if (def is InterfaceTypeDefinitionNode) {
        _declare(def.name, _Kind.interface, def.fields);
      } else if (def is InterfaceTypeExtensionNode) {
        _declare(def.name, _Kind.interface, def.fields);
      } else if (def is UnionTypeDefinitionNode) {
        _declare(def.name, _Kind.union);
      } else if (def is UnionTypeExtensionNode) {
        _declare(def.name, _Kind.union);
      } else if (def is EnumTypeDefinitionNode) {
        _declare(def.name, _Kind.enumeration);
      } else if (def is EnumTypeExtensionNode) {
        _declare(def.name, _Kind.enumeration);
      } else if (def is InputObjectTypeDefinitionNode) {
        _declare(def.name, _Kind.input);
      } else if (def is InputObjectTypeExtensionNode) {
        _declare(def.name, _Kind.input);
      } else if (def is ScalarTypeDefinitionNode) {
        _declare(def.name, _Kind.scalar);
      } else if (def is ScalarTypeExtensionNode) {
        _declare(def.name, _Kind.scalar);
      } else if (def is SchemaDefinitionNode) {
        _rootsFrom(def.operationTypes);
      } else if (def is SchemaExtensionNode) {
        _rootsFrom(def.operationTypes);
      }
    }
  }

  void _declare(
    NameNode name,
    _Kind kind, [
    List<FieldDefinitionNode> fields = const [],
  ]) {
    final info = _types.putIfAbsent(name.value, () => _TypeInfo(kind));
    for (final field in fields) {
      info.fields[field.name.value] = field;
    }
  }

  void _rootsFrom(List<OperationTypeDefinitionNode> operationTypes) {
    for (final op in operationTypes) {
      _roots[op.operation] = op.type.name.value;
    }
  }

  /// Without a `schema { ... }` block GraphQL uses types named Query,
  /// Mutation and Subscription.
  void _applyDefaultRoots() {
    if (_roots.isNotEmpty) return;
    const names = {
      OperationType.query: 'Query',
      OperationType.mutation: 'Mutation',
      OperationType.subscription: 'Subscription',
    };
    names.forEach((op, name) {
      if (_types.containsKey(name)) _roots[op] = name;
    });
  }

  // -------------------------------------------------------------------------
  // Operations and fragments
  // -------------------------------------------------------------------------

  void _operation(OperationDefinitionNode op) {
    for (final variable in op.variableDefinitions) {
      final type = _namedType(variable.type);
      if (!_types.containsKey(type.name.value)) {
        _report(
          'Unknown type "${type.name.value}" for variable '
          '"\$${variable.variable.name.value}".',
          type.name,
        );
      }
    }

    final rootName = _roots[op.type];
    if (rootName == null || !_types.containsKey(rootName)) {
      _report('Schema does not define a ${op.type.name} type.', op.name);
      return;
    }
    _selections(rootName, op.selectionSet, isRoot: true);
  }

  void _fragment(FragmentDefinitionNode fragment) {
    final on = fragment.typeCondition.on.name.value;
    // As in [_field]: introspection types are trusted.
    if (on.startsWith('__')) return;
    if (!_types.containsKey(on)) {
      _report(
        'Fragment "${fragment.name.value}" is on unknown type "$on".',
        fragment.typeCondition.on.name,
      );
      return;
    }
    _selections(on, fragment.selectionSet);
  }

  void _selections(
    String parentName,
    SelectionSetNode set, {
    bool isRoot = false,
  }) {
    for (final selection in set.selections) {
      if (selection is FieldNode) {
        _field(parentName, selection, isRoot: isRoot);
      } else if (selection is InlineFragmentNode) {
        final cond = selection.typeCondition?.on.name.value;
        if (cond == null) {
          _selections(parentName, selection.selectionSet);
        } else if (!_types.containsKey(cond)) {
          _report(
            'Inline fragment on unknown type "$cond".',
            selection.typeCondition!.on.name,
          );
        } else {
          _selections(cond, selection.selectionSet);
        }
      } else if (selection is FragmentSpreadNode) {
        if (!_fragments.contains(selection.name.value)) {
          _report(
              'Unknown fragment "${selection.name.value}".', selection.name);
        }
      }
    }
  }

  void _field(String parentName, FieldNode field, {required bool isRoot}) {
    final name = field.name.value;
    if (name == '__typename') return;
    // Introspection types aren't part of the SDL; trust them.
    if (isRoot && (name == '__schema' || name == '__type')) return;

    final parent = _types[parentName];
    if (parent == null) return;

    if (parent.kind == _Kind.union) {
      _report(
        'Cannot query field "$name" on union "$parentName"; select it inside '
        'an inline fragment (... on Member).',
        field.name,
      );
      return;
    }

    final def = parent.fields[name];
    if (def == null) {
      final hint = _suggest(name, parent.fields.keys);
      _report(
        'Cannot query field "$name" on type "$parentName".'
        '${hint == null ? '' : ' Did you mean "$hint"?'}',
        field.name,
      );
      return;
    }

    _arguments(parentName, field, def);

    final selection = field.selectionSet;
    if (selection == null) return;
    final returnType = _namedType(def.type).name.value;
    final returnInfo = _types[returnType];
    if (returnInfo == null) return;
    if (returnInfo.kind == _Kind.scalar ||
        returnInfo.kind == _Kind.enumeration) {
      _report(
        'Field "$name" returns "$returnType", which has no subfields to select.',
        field.name,
      );
      return;
    }
    _selections(returnType, selection);
  }

  void _arguments(String parentName, FieldNode field, FieldDefinitionNode def) {
    final declared = {for (final a in def.args) a.name.value: a};
    final given = <String>{};
    for (final arg in field.arguments) {
      given.add(arg.name.value);
      if (!declared.containsKey(arg.name.value)) {
        _report(
          'Unknown argument "${arg.name.value}" on field '
          '"${field.name.value}" of type "$parentName".',
          arg.name,
        );
      }
    }
    for (final arg in declared.values) {
      final required = arg.type.isNonNull && arg.defaultValue == null;
      if (required && !given.contains(arg.name.value)) {
        _report(
          'Field "${field.name.value}" on type "$parentName" is missing '
          'required argument "${arg.name.value}".',
          field.name,
        );
      }
    }
  }

  // -------------------------------------------------------------------------
  // Helpers
  // -------------------------------------------------------------------------

  static NamedTypeNode _namedType(TypeNode type) {
    if (type is NamedTypeNode) return type;
    return _namedType((type as ListTypeNode).type);
  }

  /// Records an issue at [at]. Only name nodes carry a source span in
  /// package:gql, so callers pass the name of the offending construct.
  void _report(String message, NameNode? at) {
    final start = at?.span?.start;
    _issues.add(
      ValidationIssue(
        message,
        line: start == null ? null : start.line + 1,
        column: start == null ? null : start.column + 1,
      ),
    );
  }

  /// The closest of [candidates] to [name] if it is near enough to be a typo.
  static String? _suggest(String name, Iterable<String> candidates) {
    String? best;
    var bestDistance = 3;
    for (final candidate in candidates) {
      final distance = _distance(name.toLowerCase(), candidate.toLowerCase());
      if (distance < bestDistance && distance <= candidate.length ~/ 2) {
        best = candidate;
        bestDistance = distance;
      }
    }
    return best;
  }

  static int _distance(String a, String b) {
    var previous = List<int>.generate(b.length + 1, (i) => i);
    for (var i = 1; i <= a.length; i++) {
      final current = List<int>.filled(b.length + 1, 0)..[0] = i;
      for (var j = 1; j <= b.length; j++) {
        final cost = a[i - 1] == b[j - 1] ? 0 : 1;
        current[j] = [
          previous[j] + 1,
          current[j - 1] + 1,
          previous[j - 1] + cost,
        ].reduce((x, y) => x < y ? x : y);
      }
      previous = current;
    }
    return previous[b.length];
  }
}
