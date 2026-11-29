import 'package:code_builder/code_builder.dart';
import 'schema/schema_generator.dart' show FieldTypeInfo, SchemaGenerator;

/// Structural (code_builder-based) emission for the freezed-class shapes
/// this generator produces in several places (schema inputs/models, request
/// variables, per-operation response models, request classes), so every
/// call site builds the same AST instead of hand-writing matching
/// StringBuffer output. A final `DartFormatter` pass (run once over the
/// whole generated file, same as before this module existed) is what makes
/// the output readable — this only needs to be structurally correct.
final _emitter = DartEmitter(useNullSafetySyntax: true);

String emitSpec(Spec spec) => spec.accept(_emitter).toString();

/// Wraps a raw Dart expression string as a lambda-renderable body
/// (`=> expr`), matching every getter/method this generator emits.
///
/// Goes through [refer] (not `CodeExpression(...).code`, which shadows
/// [Expression.code] with the plain, non-lambda-tagged [Code] it wraps) so
/// the emitter's lambda detection (`code is ToCodeExpression`) sees it.
Code _exprBody(String expr) => refer(expr).code;

Parameter _namedParam(
  String name, {
  required String type,
  bool required = false,
  List<Expression> annotations = const [],
}) {
  return Parameter((p) => p
    ..name = name
    ..named = true
    ..required = required
    ..type = refer(type)
    ..annotations.addAll(annotations));
}

/// The annotation of a generated freezed class. Unless [patterns] is set,
/// freezed's `map`/`when` extension is turned off: it is a large share of the
/// generated code, and `switch` covers it. With [patterns] the class is left
/// to freezed's own defaults and the project's `build.yaml`.
Expression _freezedAnnotation(bool patterns) => patterns
    ? refer('freezed')
    : const CodeExpression(Code('Freezed(map: FreezedMapOptions.none, '
        'when: FreezedWhenOptions.none)'));

/// `@freezed abstract class X with _$X { const factory X({...}) = _X;
/// factory X.fromJson(json) => _$XFromJson(json); }` — the shape shared by
/// every Vars/Model/Input class this generator emits, whatever field set
/// backs it.
///
/// [includeIfNull] mirrors freezed_annotation's `@JsonKey(includeIfNull:)`:
/// pass false so an unset optional field is omitted from `toJson()` instead
/// of serialized as an explicit `null` (used for Input/Vars classes sent to
/// the server; response Model classes default to true). It also doubles as
/// the response-vs-request signal for whether this class gets an injected
/// `typename` field — see the comment where it's added below.
Class freezedDataClass({
  required String className,
  required Map<String, FieldTypeInfo> fields,
  bool includeIfNull = true,
  List<String> implementsTypes = const [],
  required bool freezedPatterns,
}) {
  final params = <Parameter>[];
  fields.forEach((rawName, typeInfo) {
    final dartName = SchemaGenerator.safeIdentifier(rawName);
    final keyArgs = <String>[
      if (dartName != rawName) "name: '$rawName'",
      if (!includeIfNull &&
          !typeInfo.isRequired &&
          typeInfo.defaultValue == null)
        'includeIfNull: false',
    ];
    final isRequired = typeInfo.defaultValue == null && typeInfo.isRequired;
    final type = typeInfo.defaultValue != null || isRequired
        ? typeInfo.dartType
        : '${typeInfo.dartType}?';

    params.add(_namedParam(
      dartName,
      type: type,
      required: isRequired,
      annotations: [
        if (keyArgs.isNotEmpty)
          CodeExpression(Code('JsonKey(${keyArgs.join(', ')})')),
        if (typeInfo.defaultValue != null)
          CodeExpression(Code('Default(${typeInfo.defaultValue})')),
      ],
    ));
  });

  // Response models (includeIfNull: true — see the doc comment above) get
  // an optional `typename` field wired to the wire's `__typename`, which
  // TypenameLink injects into every selection set. Without this, the value
  // is silently dropped by fromJson (nothing declares it) and can never be
  // reproduced by toJson — and since GraphQLClient.cache.writeQuery is
  // called with the *parsed* model, not the raw response map, __typename
  // then never reaches the cache at all, permanently breaking
  // matchingQueryKeys/invalidateQueries(types: ...) for every generated
  // model. Vars/Input classes (includeIfNull: false) never come from a
  // response, so they skip it — and if a real schema field happens to be
  // named `typename` (vanishingly unlikely), that field wins and this is
  // skipped rather than silently colliding with it.
  if (includeIfNull &&
      !fields.keys
          .any((raw) => SchemaGenerator.safeIdentifier(raw) == 'typename')) {
    params.add(_namedParam(
      'typename',
      type: 'String?',
      annotations: [
        CodeExpression(
            Code("JsonKey(name: '__typename', includeIfNull: false)")),
      ],
    ));
  }

  return Class((b) => b
    ..abstract = true
    ..name = className
    ..annotations.add(_freezedAnnotation(freezedPatterns))
    ..mixins.add(refer('_\$$className'))
    ..implements.addAll(implementsTypes.map(refer))
    ..constructors.addAll([
      Constructor((c) => c
        ..constant = true
        ..factory = true
        ..redirect = refer('_$className')
        ..optionalParameters.addAll(params)),
      Constructor((c) => c
        ..factory = true
        ..name = 'fromJson'
        ..requiredParameters.add(Parameter((p) => p
          ..name = 'json'
          ..type = refer('Map<String, dynamic>')))
        ..body = _exprBody('_\$${className}FromJson(json)')),
    ]));
}

/// `sealed class Union { factory Union.fromJson(json) => switch
/// (json['__typename']) {...} }` — a GraphQL union. Members are the freezed
/// model classes (which `implements` this), so a union-typed field can be
/// parsed by `json_serializable` and exhaustively `switch`ed on.
/// [members] maps each wire `__typename` to its Dart model class.
Class sealedUnion({
  required String className,
  required Map<String, String> members,
  String? fallback,
}) {
  final cases = members.entries
      .map((e) => "'${e.key}' => ${e.value}.fromJson(json),")
      .join();
  return Class((b) => b
    ..sealed = true
    ..name = className
    ..constructors.addAll([
      Constructor((c) => c..constant = true),
      Constructor((c) => c
        ..factory = true
        ..name = 'fromJson'
        ..requiredParameters.add(Parameter((p) => p
          ..name = 'json'
          ..type = refer('Map<String, dynamic>')))
        ..lambda = true
        ..body = Code("switch (json['__typename']) { $cases "
            "${fallback != null ? '_ => $fallback.fromJson(json),' : "final t => throw ArgumentError('Unknown $className __typename: \$t'),"} }")),
    ])
    ..methods.add(Method((m) => m
      ..returns = refer('Map<String, dynamic>')
      ..name = 'toJson')));
}

/// `@freezed abstract class XReq extends GraphQLRequest<Model, Vars> with
/// _$XReq { ... }` — the request-class shape shared by every generated
/// operation (both `.graphql`-file operations and schema-derived Query /
/// Mutation fields): standard request fields, a single `_document` source
/// of truth for the query text, and a `_documentNode` parsed once per
/// class.
Class freezedRequestClass({
  required String reqClassName,
  required String varsClassName,
  required String modelClassName,
  required String docStr,
  required String operationName,
  required String parseDataExpr,
  required bool freezedPatterns,
}) {
  Method getter(String name, String returns, String expr) => Method((m) => m
    ..annotations.add(refer('override'))
    ..type = MethodType.getter
    ..returns = refer(returns)
    ..name = name
    ..body = _exprBody(expr));

  return Class((b) => b
    ..abstract = true
    ..name = reqClassName
    ..annotations.add(_freezedAnnotation(freezedPatterns))
    ..extend = refer('GraphQLRequest<$modelClassName, $varsClassName>')
    ..mixins.add(refer('_\$$reqClassName'))
    ..constructors.addAll([
      Constructor((c) => c
        ..constant = true
        ..factory = true
        ..redirect = refer('_$reqClassName')
        ..optionalParameters.addAll([
          _namedParam('variables', type: varsClassName, required: true),
          _namedParam('fetchPolicy', type: 'FetchPolicy?'),
          _namedParam('errorPolicy', type: 'ErrorPolicy?'),
          _namedParam('headers', type: 'Map<String, String>?'),
          _namedParam('cancelToken', type: 'CancelToken?'),
          _namedParam('optimisticResponse', type: '$modelClassName?'),
          _namedParam('staleTime', type: 'Duration?'),
          _namedParam('cacheTime', type: 'Duration?'),
          _namedParam('retry', type: 'RetryOptions?'),
          _namedParam('refetchInterval', type: 'Duration?'),
        ])),
      Constructor((c) => c
        ..constant = true
        ..name = '_'),
    ])
    ..fields.addAll([
      // Single source of truth for the query text — document and
      // documentNode both read from this instead of embedding it twice.
      Field((f) => f
        ..static = true
        ..modifier = FieldModifier.constant
        ..type = refer('String')
        ..name = '_document'
        ..assignment = Code('r"""$docStr"""')),
      // Parsed once per class, skipping even the string-keyed cache lookup
      // GraphQLRequest.documentNode's default falls back to.
      Field((f) => f
        ..static = true
        ..modifier = FieldModifier.final$
        ..type = refer('DocumentNode')
        ..name = '_documentNode'
        ..assignment = Code('GraphQLClient.getParsedDocument(_document)')),
    ])
    ..methods.addAll([
      getter('document', 'String', '_document'),
      getter('documentNode', 'DocumentNode', '_documentNode'),
      getter('operationName', 'String', '"$operationName"'),
      Method((m) => m
        ..annotations.add(refer('override'))
        ..returns = refer('Map<String, dynamic>')
        ..name = 'toJsonVars'
        ..requiredParameters.add(Parameter((p) => p
          ..name = 'vars'
          ..type = refer(varsClassName)))
        ..body = _exprBody('(vars as dynamic).toJson()')),
      Method((m) => m
        ..annotations.add(refer('override'))
        ..returns = refer(modelClassName)
        ..name = 'parseData'
        ..requiredParameters.add(Parameter((p) => p
          ..name = 'json'
          ..type = refer('Map<String, dynamic>')))
        ..body = _exprBody(parseDataExpr)),
      Method((m) => m
        ..annotations.add(refer('override'))
        ..returns = refer(reqClassName)
        ..name = 'copyWithRequest'
        ..optionalParameters.addAll([
          _namedParam('variables', type: '$varsClassName?'),
          _namedParam('fetchPolicy', type: 'FetchPolicy?'),
          _namedParam('errorPolicy', type: 'ErrorPolicy?'),
          _namedParam('headers', type: 'Map<String, String>?'),
          _namedParam('cancelToken', type: 'CancelToken?'),
          _namedParam('optimisticResponse', type: '$modelClassName?'),
        ])
        ..body = _exprBody('''copyWith(
          variables: variables ?? this.variables,
          fetchPolicy: fetchPolicy ?? this.fetchPolicy,
          errorPolicy: errorPolicy ?? this.errorPolicy,
          headers: headers ?? this.headers,
          cancelToken: cancelToken ?? this.cancelToken,
          optimisticResponse: optimisticResponse ?? this.optimisticResponse,
          staleTime: staleTime ?? this.staleTime,
          cacheTime: cacheTime ?? this.cacheTime,
          retry: retry ?? this.retry,
          refetchInterval: refetchInterval ?? this.refetchInterval,
        )''')),
    ]));
}

/// `@JsonEnum() enum Name { @JsonValue("WIRE_VALUE") dartName, ... }` — every
/// schema enum this generator emits. [values] maps each wire value (e.g.
/// `ADMIN_USER`) to its Dart identifier (e.g. `adminUser`).
///
/// Each enum also gets `static Name? fromString(String? value)`, which maps a
/// wire value back to its constant — `null` for `null` or an unknown value —
/// and a `String get value` returning the constant's wire value, so the two
/// round-trip.
Enum jsonEnum({
  required String name,
  required Map<String, String> values,
}) {
  final cases = values.entries.map((e) => "'${e.key}' => $name.${e.value},");
  return Enum((b) => b
    ..name = name
    ..annotations.add(CodeExpression(Code('JsonEnum()')))
    ..values.addAll(values.entries.map((e) => EnumValue((v) => v
      ..name = e.value
      ..annotations.add(CodeExpression(Code('JsonValue("${e.key}")'))))))
    ..methods.add(Method((m) => m
      ..name = 'value'
      ..type = MethodType.getter
      ..returns = refer('String')
      ..lambda = true
      ..body = Code(
          'switch (this) { ${values.entries.map((e) => "$name.${e.value} => '${e.key}',").join()} }')))
    ..methods.add(Method((m) => m
      ..name = 'fromString'
      ..static = true
      ..returns = refer('$name?')
      ..requiredParameters.add(Parameter((p) => p
        ..name = 'value'
        ..type = refer('String?')))
      ..lambda = true
      ..body = Code('switch (value) { ${cases.join()} _ => null }'))));
}

Parameter _operationParam(String rawName, FieldTypeInfo info) {
  final dartName = SchemaGenerator.safeIdentifier(rawName);
  return Parameter((p) {
    p
      ..name = dartName
      ..named = true;
    if (info.defaultValue != null) {
      p
        ..type = refer(info.dartType)
        ..defaultTo = Code(info.defaultValue!);
    } else if (info.isRequired) {
      p
        ..type = refer(info.dartType)
        ..required = true;
    } else {
      p.type = refer('${info.dartType}?');
    }
  });
}

/// One `future`/`stream`/`refetch` execution method on a generated
/// `GraphQLClient` extension, e.g.:
/// ```dart
/// Future<Model> methodName({...args, fetchPolicy, errorPolicy, headers, cancelToken}) {
///   return future(ReqClassName(variables: VarsClassName(...args), fetchPolicy: ..., ...));
/// }
/// ```
/// [kind] is `'future'`, `'stream'`, or `'refetch'` — it picks the
/// `GraphQLClient` method called and the return type wrapper (`Future`/
/// `Stream`). refetch has no `fetchPolicy` param (it always forces
/// `FetchPolicy.networkOnly` internally).
///
/// When [unwrapField] is set the request's data is an object holding the
/// result in that field, and the method returns the field
/// ([modelClassName] is then the field's type).
Method clientExtensionMethod({
  required String kind,
  required String methodName,
  required String modelClassName,
  required String reqClassName,
  required String varsClassName,
  required Map<String, FieldTypeInfo> args,
  String? docComment,
  String? unwrapField,
}) {
  final isRefetch = kind == 'refetch';
  final isStream = kind == 'stream';

  final varNames = args.keys.map(SchemaGenerator.safeIdentifier);
  final varsArg = args.isEmpty
      ? 'const $varsClassName()'
      : '$varsClassName(${varNames.map((n) => '$n: $n,').join()})';

  final callArgs = [
    'variables: $varsArg,',
    if (!isRefetch) 'fetchPolicy: fetchPolicy,',
    'errorPolicy: errorPolicy,',
    'headers: headers,',
    'cancelToken: cancelToken,',
  ].join();

  return Method((m) => m
    ..docs.addAll([if (docComment != null) '/// $docComment'])
    ..returns = refer('${isStream ? 'Stream' : 'Future'}<$modelClassName>')
    ..name = methodName
    ..optionalParameters.addAll([
      for (final entry in args.entries) _operationParam(entry.key, entry.value),
      if (!isRefetch) _namedParam('fetchPolicy', type: 'FetchPolicy?'),
      _namedParam('errorPolicy', type: 'ErrorPolicy?'),
      _namedParam('headers', type: 'Map<String, String>?'),
      _namedParam('cancelToken', type: 'CancelToken?'),
    ])
    ..body = Code('return $kind($reqClassName($callArgs))'
        '${unwrapField == null ? '' : '.${isStream ? 'map' : 'then'}((data) => data.$unwrapField)'};'));
}

/// Emits the standard `future`/`Stream`/`refetch` trio of
/// [clientExtensionMethod]s for one operation, already rendered and
/// newline-joined — the shape every operation's client extension needs,
/// whether it comes from a `.graphql` feature file (per-operation) or from
/// a schema field (`SchemaUtilityGenerator`'s per-Query/Mutation-field
/// utilities). Both call sites built this same three-method list and
/// doc-comment wording independently before this was factored out.
String emitOperationMethodTriple({
  required String methodName,
  required String modelClassName,
  required String reqClassName,
  required String varsClassName,
  required Map<String, FieldTypeInfo> args,
  String? unwrapField,
}) {
  final refetchMethodName =
      'refetch${methodName[0].toUpperCase()}${methodName.substring(1)}';
  final buffer = StringBuffer();
  for (final method in [
    clientExtensionMethod(
      kind: 'future',
      methodName: methodName,
      modelClassName: modelClassName,
      reqClassName: reqClassName,
      varsClassName: varsClassName,
      args: args,
      unwrapField: unwrapField,
      docComment: 'Future execution for $methodName',
    ),
    clientExtensionMethod(
      kind: 'stream',
      methodName: '${methodName}Stream',
      modelClassName: modelClassName,
      reqClassName: reqClassName,
      varsClassName: varsClassName,
      args: args,
      unwrapField: unwrapField,
      docComment: 'Stream execution for $methodName',
    ),
    clientExtensionMethod(
      kind: 'refetch',
      methodName: refetchMethodName,
      modelClassName: modelClassName,
      reqClassName: reqClassName,
      varsClassName: varsClassName,
      args: args,
      unwrapField: unwrapField,
      docComment:
          'Refetch execution for $methodName (bypasses cache with FetchPolicy.networkOnly)',
    ),
  ]) {
    buffer.writeln(emitSpec(method));
  }
  return buffer.toString();
}

/// The single execution method a subscription gets: `Stream<Model> methodName(...)`.
/// A subscription is a long-lived stream, so it has no `future` form and
/// nothing to `refetch`; the name carries no `Stream` suffix since a stream
/// is the only thing it can be.
String emitSubscriptionMethod({
  required String methodName,
  required String modelClassName,
  required String reqClassName,
  required String varsClassName,
  required Map<String, FieldTypeInfo> args,
  String? unwrapField,
}) =>
    emitSpec(clientExtensionMethod(
      kind: 'stream',
      methodName: methodName,
      modelClassName: modelClassName,
      reqClassName: reqClassName,
      varsClassName: varsClassName,
      args: args,
      unwrapField: unwrapField,
      docComment: 'Subscription stream for $methodName',
    ));
