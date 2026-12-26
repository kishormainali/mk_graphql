import 'dart:convert';

import 'package:code_builder/code_builder.dart';
import 'schema/field_aliases.dart';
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

/// Marks where a top-level declaration starts, so that a library can be cut
/// up and formatted in parallel. Never part of the output.
const declarationStart = '\u0000\n';

/// [emitSpec] for a top-level declaration.
String emitDeclaration(Spec spec) => '$declarationStart${emitSpec(spec)}';

/// Wraps a raw Dart expression string as a lambda-renderable body
/// (`=> expr`), matching every getter/method this generator emits.
///
/// Goes through [refer] (not `CodeExpression(...).code`, which shadows
/// [Expression.code] with the plain, non-lambda-tagged [Code] it wraps) so
/// the emitter's lambda detection (`code is ToCodeExpression`) sees it.
Code _exprBody(String expr) => refer(expr).code;

/// [value] as a Dart string literal.
String stringLiteral(String value) => jsonEncode(value).replaceAll(r'$', r'\$');

/// A GraphQL description as doc comment lines.
List<String> _docs(String? description) => [
      if (description != null && description.trim().isNotEmpty)
        for (final line in const LineSplitter().convert(description.trim()))
          '/// $line'.trimRight(),
    ];

Expression _deprecated(String reason) =>
    CodeExpression(Code('Deprecated(${stringLiteral(reason)})'));

/// Heads a library containing [code]: freezed copies `@JsonSerializable` from
/// the constructor to the class, but the analyzer warns about it there.
String ignoresFor(String code) => [
      '// ignore_for_file: type=lint',
      if (code.contains('@JsonSerializable('))
        '// ignore_for_file: invalid_annotation_target',
    ].join('\n');

/// Keeps uploads as they are in `toJson()`, for the link to find and send as
/// multipart files. Needed once in each library with an upload field.
const uploadConverter = 'dynamic _upload(dynamic value) => value;';

/// Reads a model field that a query on a union or interface selected under an
/// alias. Elsewhere it has its own name.
const aliasReader = 'Object? _aliased(Map<dynamic, dynamic> json, String key) '
    "=> json['\${key}${FieldAliases.modelSeparator}\${json['__typename']}'] ?? json[key];";

Parameter _namedParam(
  String name, {
  required String type,
  bool required = false,
  List<Expression> annotations = const [],
  String? description,
}) {
  return Parameter((p) => p
    ..docs.addAll(_docs(description))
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
Expression _freezedAnnotation(bool patterns, {bool ownToJson = false}) {
  final options = [
    if (ownToJson) 'toJson: false',
    if (!patterns) ...[
      'map: FreezedMapOptions.none',
      'when: FreezedWhenOptions.none',
    ],
  ];
  return options.isEmpty
      ? refer('freezed')
      : CodeExpression(Code('Freezed(${options.join(', ')})'));
}

/// The enum of the fields of [className] that `explicitNulls` can name.
String _nullableEnum(String className) => '${className}Nullable';

/// The fields a request class can send as an explicit null, by their names in
/// the enum. Leaving an optional field out means "unchanged" to many servers,
/// and null "clear it", but both are null in Dart.
Map<String, String> _nullableFields(Map<String, FieldTypeInfo> fields) => {
      for (final MapEntry(key: raw, value: name)
          in SchemaGenerator.identifiers(fields.keys).entries)
        if (fields[raw]!.acceptsNull)
          // The enum's own members.
          raw: const {'index', 'values', 'graphQLName'}.contains(name)
              ? 'g${name[0].toUpperCase()}${name.substring(1)}'
              : name,
    };

/// [freezedDataClass] as a top-level declaration, followed for a request class
/// by the enum its `explicitNulls` takes.
String emitDataClass({
  required String className,
  required Map<String, FieldTypeInfo> fields,
  bool includeIfNull = true,
  List<String> implementsTypes = const [],
  bool isOneOf = false,
  String? description,
  required bool freezedPatterns,
}) {
  final nullable = includeIfNull || isOneOf
      ? const <String, String>{}
      : _nullableFields(fields);
  final code = emitDeclaration(freezedDataClass(
    className: className,
    fields: fields,
    includeIfNull: includeIfNull,
    implementsTypes: implementsTypes,
    isOneOf: isOneOf,
    description: description,
    freezedPatterns: freezedPatterns,
    hasExplicitNulls: nullable.isNotEmpty,
  ));
  if (nullable.isEmpty) return code;
  final name = _nullableEnum(className);
  final values = nullable.entries.map((e) => "${e.value}('${e.key}')");
  return '$code\n$declarationStart'
      '/// The fields [$className.explicitNulls] can send as null.\n'
      'enum $name { ${values.join(', ')}; '
      'const $name(this.graphQLName); final String graphQLName; }';
}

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
  // An input of which exactly one field must be set (`@oneOf`).
  bool isOneOf = false,
  String? description,
  // Adds `explicitNulls`; see [emitDataClass].
  bool hasExplicitNulls = false,
  required bool freezedPatterns,
}) {
  final params = <Parameter>[];
  final names = SchemaGenerator.identifiers(fields.keys);
  fields.forEach((rawName, typeInfo) {
    final dartName = names[rawName]!;
    final isUpload = SchemaGenerator.unwrapDartType(typeInfo.dartType) ==
        SchemaGenerator.uploadType;
    final keyArgs = <String>[
      if (isUpload) 'fromJson: _upload, toJson: _upload',
      if (typeInfo.hasAlias) 'readValue: _aliased',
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
      description: typeInfo.description,
      annotations: [
        if (typeInfo.deprecationReason case final reason?) _deprecated(reason),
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

  if (hasExplicitNulls) {
    params.add(_namedParam(
      'explicitNulls',
      type: 'Set<${_nullableEnum(className)}>',
      description: 'Fields to send as null, whatever their value here. '
          'Other null fields are left out.',
      annotations: [
        const CodeExpression(
            Code('JsonKey(includeFromJson: false, includeToJson: false)')),
        const CodeExpression(Code('Default(const {})')),
      ],
    ));
  }
  final explicitToJson = fields.values.any((f) => f.isInputObject);

  return Class((b) => b
    ..docs.addAll(_docs(description))
    ..abstract = true
    ..name = className
    ..annotations
        .add(_freezedAnnotation(freezedPatterns, ownToJson: hasExplicitNulls))
    ..mixins.add(refer('_\$$className'))
    ..implements.addAll(implementsTypes.map(refer))
    ..constructors.addAll([
      Constructor((c) => c
        ..constant = true
        ..factory = true
        ..redirect = refer('_$className')
        ..annotations.addAll([
          // Plain maps all the way down, or an upload inside an input object
          // would stay out of the link's sight.
          if (explicitToJson || hasExplicitNulls)
            CodeExpression(Code('JsonSerializable(${[
              if (explicitToJson) 'explicitToJson: true',
              if (hasExplicitNulls) 'createToJson: true',
            ].join(', ')})')),
          if (isOneOf && names.isNotEmpty)
            CodeExpression(Code("Assert('"
                '${names.values.map((n) => '($n == null ? 0 : 1)').join(' + ')}'
                " == 1', 'Set exactly one field')")),
        ])
        ..optionalParameters.addAll(params)),
      Constructor((c) => c
        ..factory = true
        ..name = 'fromJson'
        ..requiredParameters.add(Parameter((p) => p
          ..name = 'json'
          ..type = refer('Map<String, dynamic>')))
        ..body = _exprBody('_\$${className}FromJson(json)')),
      if (hasExplicitNulls)
        // Lets the class have a method of its own.
        Constructor((c) => c
          ..constant = true
          ..name = '_'),
    ])
    ..methods.addAll([
      if (hasExplicitNulls)
        Method((m) => m
          ..returns = refer('Map<String, dynamic>')
          ..name = 'toJson'
          ..body = _exprBody('{..._\$${className}ToJson(this as _$className), '
              'for (final field in explicitNulls) field.graphQLName: null}')),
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

/// [document] as a raw string, or an escaped one if it has both kinds of
/// triple quotes (a block string argument has the first).
Code _documentLiteral(String document) {
  for (final quotes in const ['"""', "'''"]) {
    if (!document.contains(quotes)) return Code('r$quotes$document$quotes');
  }
  return Code(stringLiteral(document));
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
        ..assignment = _documentLiteral(docStr)),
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
/// schema enum this generator emits. [values] pairs each wire value (e.g.
/// `ADMIN_USER`) with its Dart identifier (e.g. `adminUser`).
///
/// Each enum also gets `static Name? fromString(String? value)`, which maps a
/// wire value back to its constant — `null` for `null` or an unknown value —
/// and a `String get value` returning the constant's wire value, so the two
/// round-trip.
Enum jsonEnum({
  required String name,
  required List<
          ({
            String wire,
            String name,
            String? description,
            String? deprecationReason,
          })>
      values,
  String? description,
}) {
  final cases = values.map((v) => "'${v.wire}' => $name.${v.name},");
  return Enum((b) => b
    ..docs.addAll(_docs(description))
    ..name = name
    ..annotations.add(CodeExpression(Code('JsonEnum()')))
    ..values.addAll(values.map((value) => EnumValue((v) => v
      ..docs.addAll(_docs(value.description))
      ..name = value.name
      ..annotations.addAll([
        if (value.deprecationReason case final reason?) _deprecated(reason),
        CodeExpression(Code('JsonValue("${value.wire}")')),
      ]))))
    ..methods.add(Method((m) => m
      ..name = 'value'
      ..type = MethodType.getter
      ..returns = refer('String')
      ..lambda = true
      ..body = Code(
          'switch (this) { ${values.map((v) => "$name.${v.name} => '${v.wire}',").join()} }')))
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

/// Parameters the client methods have besides the operation's variables.
const _methodParams = {
  'fetchPolicy',
  'errorPolicy',
  'headers',
  'cancelToken',
};

/// [GraphQLClient] members, which hide an extension method of that name.
const _clientMembers = {
  'cache',
  'connectionState',
  'connectionStateStream',
  'defaultCacheTime',
  'defaultErrorPolicy',
  'defaultFetchPolicy',
  'defaultRetry',
  'defaultStaleTime',
  'dispose',
  'fetchMore',
  'future',
  'invalidateQueries',
  'loggerOptions',
  'maxConcurrentBackgroundRefetches',
  'notifyAppPaused',
  'notifyAppResumed',
  'notifyReconnected',
  'refetch',
  'refetchStream',
  'request',
  'stream',
  'watchQuery',
};

/// The client method for the operation or root field called [rawName].
String clientMethodName(String rawName) {
  final name = SchemaGenerator.safeIdentifier(rawName);
  return _clientMembers.contains(name)
      ? 'g${name[0].toUpperCase()}${name.substring(1)}'
      : name;
}

Parameter _operationParam(String dartName, FieldTypeInfo info) {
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

  final varNames = SchemaGenerator.identifiers(args.keys);
  // The method's own parameters win: a `$headers` variable is `gHeaders`.
  final paramNames = varNames.map((raw, name) => MapEntry(
      raw,
      _methodParams.contains(name)
          ? 'g${name[0].toUpperCase()}${name.substring(1)}'
          : name));
  final hasNullable = _nullableFields(args).isNotEmpty;
  // A `$future` variable would hide the method called.
  final call = paramNames.containsValue(kind) ? 'this.$kind' : kind;
  final varsArg = args.isEmpty
      ? 'const $varsClassName()'
      : '$varsClassName(${varNames.entries.map((e) => '${e.value}: ${paramNames[e.key]},').join()}'
          '${hasNullable ? 'explicitNulls: explicitNulls,' : ''})';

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
      for (final entry in args.entries)
        _operationParam(paramNames[entry.key]!, entry.value),
      if (hasNullable)
        Parameter((p) => p
          ..name = 'explicitNulls'
          ..named = true
          ..type = refer('Set<${_nullableEnum(varsClassName)}>')
          ..defaultTo = const Code('const {}')),
      if (!isRefetch) _namedParam('fetchPolicy', type: 'FetchPolicy?'),
      _namedParam('errorPolicy', type: 'ErrorPolicy?'),
      _namedParam('headers', type: 'Map<String, String>?'),
      _namedParam('cancelToken', type: 'CancelToken?'),
    ])
    ..body = Code('return $call($reqClassName($callArgs))'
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
