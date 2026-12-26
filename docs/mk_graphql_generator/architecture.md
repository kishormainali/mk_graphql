# Generator Architecture

For contributors working on `mk_graphql_generator` itself. See [Generated Output](generated-output.md) first for the *output* contract this architecture produces.

## Pipeline

```
builder.dart (MkGraphQLBuilder)
  └─ await GeneratorOrchestrator.generateForGraphQLFile(...)   [async — see below]
       ├─ _resolveGenerationContext   — paths, isSchemaFile, schema-derived name sets
       ├─ _generateSchemaSharedFiles  — SchemaGenerator.generateEnums/generateInputs/generateObjectTypes
       ├─ _generateSchemaUtilitiesCode — SchemaUtilityGenerator.generateSchemaUtilities
       ├─ _generateOperations         — classes and client methods of every operation in the file
       │    ├─ _resolveSelectionModel / _collectEffectiveFields / _collectUsedFragmentNames
       │    └─ _generateFreezedClassWithTypes / _generateFreezedRequest
       ├─ _generateRootBarrel         — assembles generated/{fileName}.gql.dart
       └─ _formatGeneratedFiles       — DartFormatter, parallelized across isolates (see below)
```

`generateForGraphQLFile` is `async` (`Future<GeneratedBundle>`) — required so `_formatGeneratedFiles` can fan formatting out across isolates (each `DartFormatter.format()` call is independent, pure, and CPU-bound; profiling found it dominates generation time, and a schema's root barrel — which bundles every schema utility and every operation's client extension method into one file — is disproportionately expensive to format).

`MkGraphQLBuilder` (`lib/builder.dart`) is the `build_runner` entry point. `build_runner` reads a builder's `buildExtensions` once, so they are a function of the configuration alone: every `{dir}/{file}.graphql` produces `{dir}/generated/{file}.gql.dart`, and the schema file also produces the shared `enums`, `inputs` and `models` libraries. Nothing may depend on file contents, and no output may be declared twice — `build_runner` fails the build on either. `test/build_outputs_test.dart` checks both. `build()` parses each file once and hands the result (`preParsed`) to validation and generation.

## `ParsedGraphQLDocument` (parser)

A thin wrapper (`lib/src/parser/graphql_parser.dart`) around `package:gql`'s AST parser that buckets a parsed document's definitions into `operations`, `fragments`, `objectTypes`, `enumTypes`, `inputTypes`, `unionTypes`, `scalarTypes`. Used for both the schema file and every operations file — a schema file is just a `ParsedGraphQLDocument` whose `objectTypes`/`enumTypes`/`inputTypes` happen to be populated instead of `operations`.

## `SchemaGenerator` (schema-wide artifacts)

Static, stateless generation of:

- **Enums** (`generateEnums`) — one `@JsonEnum()` Dart enum per schema enum, `@JsonValue` mapping the wire `SCREAMING_CASE` to a camelCase Dart identifier, plus a `static Enum? fromString(String?)` that maps a wire value back to its constant (`null` for `null` or an unknown value) and a `String get value` returning the wire value.
- **Inputs** (`generateInputs`) — one `@freezed` class per input type, with `@JsonKey(includeIfNull: false)` on optional fields (see below).
- **Object types** (`generateObjectTypes`) — one `@freezed` `{Type}Model` class per non-root object type. Not used for operation response parsing (see [Generated Output](generated-output.md#what-modelsmodelsdart-is-for)); exists for schema-driven operations and hand-written code.
- **Type resolution** (`parseFieldType`/`formatNamedType`/`unwrapTypeName`) — the shared logic that maps a GraphQL `TypeNode` to a Dart type string plus nullability, consulting the `enumNames`/`inputNames`/`scalarNames` sets so a bare type name like `Role` resolves to the actual `Role` enum rather than falling through to the `{Name}Model` default.

`includeIfNull: false` is applied **per-field** (as `@JsonKey(includeIfNull: false)` on each optional field), not as a class-level `@JsonSerializable(includeIfNull: false)` annotation — stacking that class-level annotation on these freezed 4.x classes broke `fromJson` generation for any class that also has a `required` field. Only applied to Vars and Input classes (things sent to the server); response Model classes keep `includeIfNull: true` so `toJson()` round-trips (relevant for `optimisticResponse`) preserve explicit nulls. This matters because some GraphQL servers treat an explicit `field: null` differently from an omitted field (see the `SchemaUtilityGenerator`/`_generateFreezedClassWithTypes` call sites for exactly where each is applied).

`freezedDataClass` (the shared class-emission helper in `dart_codegen.dart`) reuses that same `includeIfNull` flag as its response-vs-request signal for one more thing: every response Model class (`includeIfNull: true`) also gets an injected `@JsonKey(name: '__typename', includeIfNull: false) String? typename` field; Vars/Input classes never do. This isn't cosmetic — `TypenameLink` injects `__typename` into every selection set on the wire, but without a declared field to catch it, `fromJson` silently drops it and `toJson()` (called by `InMemoryCache.writeQuery` on the *parsed model*, not the raw response) can never reproduce it, which permanently breaks `GraphQLClient.invalidateQueries(types: ...)`/`Cache.matchingQueryKeys(types: ...)` for every generated model — they'd only ever see a query's cached result as "untyped." Applying the class-level `@JsonSerializable(explicitToJson: true)` fix that seemed obvious for the *nested*-model version of this problem here too was tried and reverted for the same required-field-`fromJson` reason as `includeIfNull` above; the `typename` field itself is just one more ordinary optional field on the same per-field code path everything else already goes through, so it doesn't hit that issue.

## `SchemaUtilityGenerator` (schema-driven operations)

Generates, for every `Query`/`Mutation`/`Subscription` field chosen by `schema_operations` (none by default), a `{Field}Vars`/`{Field}Req` pair, a `{Field}Data` wrapper the response parses into, and extension methods on `GraphQLClient` that unwrap it — independent of whether any `.graphql` operation file selects that field. `SchemaSelection` (`lib/src/parser/schema_selection.dart`) applies the `schema_operations` option first: it narrows the root fields and works out which types need models. Only the schema file uses it: operation libraries never import or export `models/models.dart`, so that a schema change doesn't make freezed redo every operation. See [Generated Output](generated-output.md#schema-driven-operations).

## `GeneratorOrchestrator` (per-file, per-operation generation)

The largest and most important file (`lib/src/generator/orchestrator/generator_orchestrator.dart`). Its entry point `generateForGraphQLFile` handles both schema files (delegates to `SchemaGenerator`) and operation files (the per-operation logic below), returning a `Future<GeneratedBundle>` — a `Map<String, String>` of relative output path → formatted Dart source. Internally it's six named stages run in sequence (see the pipeline diagram above) rather than one large method — each stage takes the specific inputs it needs (mostly a shared `_GenContext` record built once by `_resolveGenerationContext`) and either returns its own output or mutates the shared `files` map in place, matching the rest of the codebase's imperative style.

### Response model resolution — the core design decision

`_resolveSelectionModel` is the function that decides what Dart class represents a given selection set. The rule (detailed with examples in [Generated Output](generated-output.md#response-models-are-generated-per-operation)):

1. If the selection is a sole fragment spread (`{ ...X }`), delegate to `_getOrGenerateFragmentModel`, which caches by fragment name (`fragmentModelCache`) so the same fragment always produces the same `{Fragment}Fragment` class no matter how many operations or how many places within one operation spread it. A spread with `@include`/`@skip` doesn't count as sole.
2. Otherwise, generate a class named by the selection's **path from the operation root** (`baseName` is threaded down and extended with each child field's pascalCase name), reused only within one operation (`sharedClassNames` is a fresh map per operation). All classes of a file share one library, so every name is claimed through the file's `_ClassNames`, which numbers a repeat; operation and fragment class names are reserved first. Nothing is shared across operations except via fragments.
3. `_collectEffectiveFields` flattens `FragmentSpreadNode`/`InlineFragmentNode` selections into one field per response key before generating fields. Every occurrence of a key is merged (`_mergeFields`) so the model carries the union of their sub-selections, whether selected directly or through a fragment. For a merged field, `@include`/`@skip` on the field or on a fragment around it count: the field is conditional only if every occurrence is, and when occurrences are conditioned differently, sub-fields that only a conditional one selects become nullable. A field selected once inherits the conditions of the fragments around it. Before any of this, `InlineFragmentTypes` gives inline fragments without a type condition their enclosing type, because `package:gql` cannot print them.
4. Each field's Dart nullability/type always comes from the **schema** (`SchemaGenerator.parseFieldType`/`unwrapTypeName`), regardless of which fields are or aren't selected — trimming the selection never changes what "required" means for the fields that remain.

There is deliberately **no** "does this selection satisfy every required field of the schema type" check anymore (an earlier design tried to reuse the schema-wide `{Type}Model` when a selection happened to satisfy it, and generate a scoped fallback otherwise — this produced inconsistent output where cosmetically identical queries generated different response shapes depending on incidental field coverage, and broke when a query legitimately omitted a required field, since `fromJson` on the shared model would then get called for the parts that fit). Always generating a scoped class removes that inconsistency entirely.

### Fragment document text

A request's wire document must be self-contained: if an operation spreads `...UserFields`, the server needs `fragment UserFields on User { ... }` in the request text too. `_collectUsedFragmentNames` transitively walks the selection set (including fragments spread by other fragments) and the orchestrator appends each used fragment's printed AST to the operation's printed AST before writing the `Req` class's `document` getter.

## Caching (`GeneratorCache`)

Two-tier (in-memory `Map`, then on-disk JSON under `.dart_tool/mk_graphql_cache/`) cache keyed by SHA-256 of `{cache format version}::{input path}::{input content}::{schema content digest}::{shared_dir}::{package name}::{custom scalars}::{freezed_patterns}::{schema_operations}::{schema models}::{max_selection_depth}`. Bump `GeneratorCache.version` whenever a change to the orchestrator/schema generator would produce different output for the *same* inputs — otherwise stale disk-cached bundles from a previous generator version would be served unchanged. `useCache: false` (or the [`cache: false`](configuration.md#cache) `build.yaml` option) bypasses both tiers.

The in-memory map is LRU-capped (`GeneratorCache.maxMemoryEntries`, default 500) — insertion order doubles as recency order, `get` re-inserts a hit at the end, and `put` evicts the oldest entry once over the cap — so a long-lived `build_runner watch` session doesn't grow it forever. The on-disk cache is pruned by mtime past `GeneratorCache.maxDiskEntries` (default 2000), checked every 200 writes rather than on every single one, to amortize the directory-listing cost.

## Testing

`packages/mk_graphql_generator/test/generator_test.dart` is the primary spec for this behavior — in particular the `Shared vs Partial Models Tests` group directly documents, via assertions, the model-sharing rules above (operation-scoped naming, fragment reuse, flattening a mixed spread-plus-extra-fields selection). When changing `_resolveSelectionModel` or the fragment-handling functions, extend that group rather than writing a new one.
