# Generator Configuration

Configure the builder via `build.yaml` at your project root:

```yaml
targets:
  $default:
    builders:
      mk_graphql_generator:mk_graphql_builder:
        options:
          schema_path: lib/api/schema.graphql
          shared_dir: lib/shared/generated
          cache: true
```

All options are optional. Use the full builder key shown above: with just `mk_graphql_generator:`, build_runner warns about an unknown builder and ignores every option.

## `schema_path`

Path (relative to the package root) to the GraphQL schema SDL file.

- **Default**: the generator scans `lib/` recursively for the first file literally named `schema.graphql` or `schema.gql`.
- Set this explicitly if your schema file doesn't live at the default location, or if you have multiple `.graphql` files and want to be unambiguous about which one is the schema.
- Accepts either key spelling: `schema_path` or `schemaPath`.

## `shared_dir`

Directory (relative to the project) where schema-wide artifacts are written: `enums/`, `inputs/`, `models/`, and the schema barrel file (`{schemaFileName}.gql.dart`, exporting the enums, inputs and models, plus the schema-driven requests and `SchemaGraphQLClientExtension` if [`schema_operations`](#schema_operations) asks for them).

- **Default**: a `generated/` folder next to the schema file (i.e. `dirname(schema_path)/generated`).
- Accepted key spellings: `shared_dir`, `sharedDir`, `shared_path`, `sharedPath`.
- An operation file's library (`generated/{fileName}.gql.dart`) always stays next to the `.graphql` file that defines the operations — `shared_dir` only affects the schema-wide artifacts.
- Set [`schema_path`](#schema_path) along with it if the schema file may not exist when the build starts.

## `cache`

- **Default**: `true`.
- The generator keeps a two-tier (in-memory + on-disk) cache keyed by input content, schema content and the options that affect output, so `build_runner watch` avoids re-generating files whose relevant inputs haven't changed.
- Set to `false` to always regenerate from scratch — useful when debugging the generator itself, or if you suspect a stale cache (though correctness bugs here should be reported, not worked around).

See [Architecture](architecture.md#caching-generatorcache) for how the cache key is computed.

## `scalars`

Maps GraphQL scalar names to Dart types.

```yaml
scalars:
  FuzzyDateInt: int
```

- Entries here win over the built-in mappings (`DateTime`/`Date`/`Timestamp` to `DateTime`, `UUID` to `String`, `URL` to `Uri`, `Upload` to `mk_graphql`'s `Upload` (a dio `MultipartFile`), `JSON`/`JSONObject` to `Map<String, dynamic>`, and so on).
- A scalar declared in the schema with no mapping is typed `String`.

## `validate`

What to do when an operation doesn't match the schema (an unknown field, argument or type, a missing required argument, and so on).

- `error` (default, or `true`): the file fails the build, with each problem reported as `path:line:column`.
- `warn`: problems are reported, and code is still generated.
- `off` (or `false`): no check.
- Without a schema nothing is checked. Any other value is an error.

## `max_selection_depth`

How many object levels deep a selection generated from the schema goes: schema-driven operations, and fields in your operations written without a selection.

- **Default**: `6`. Deeper fields are left out. Selections you write yourself are not limited.
- Raise it for deeply nested types; in a densely linked schema the selection grows quickly with each level.
- Accepts `max_selection_depth` or `maxSelectionDepth`; must be a positive integer.

## `schema_operations`

Which `Query`, `Mutation` and `Subscription` fields get [schema-driven operations](generated-output.md#schema-driven-operations).

```yaml
schema_operations: all               # every field
# schema_operations: [user, rename]  # only these fields
```

| Value | Generated |
|---|---|
| `models` (default) | `{Type}Model` classes for the whole schema; no requests or client methods |
| `none` (or `false`, or `[]`) | None of those; `models/models.dart` is not written |
| `all` (or `true`) | Requests, client methods and `{Type}Model` classes for the whole schema |
| A list of field names | Requests and client methods for those fields, and models for exactly the types their results can reach |

- Enums and inputs are always generated, and so is everything from your own `.graphql` operation files: their models never use the schema-wide ones.
- A name in a list matches a field of that name on any of the three root types. A name that matches none fails the schema file's build; errors in other files that follow from it go away once it is fixed.
- A reached union or interface brings all its members. A reached type no longer `implements` the model of a union or interface that nothing reaches.
- Turning this down removes classes: code that used `client.{field}(...)` or a `{Type}Model` that is no longer generated stops compiling.
- Accepts `schema_operations` or `schemaOperations`; any other value is an error.
- The default was `all` before 3.0.0.
- Why you might pick `none`: on a synthetic project with 150 object types and 60 queries and 60 mutations, `none` cut builder time by 40% and `dart analyze` time by 29% compared to `all`.

## `freezed_patterns`

- **Default**: `false`. Generated freezed classes are annotated `@Freezed(map: FreezedMapOptions.none, when: FreezedWhenOptions.none)`, so freezed writes no `{Class}Patterns` extension (`map`, `maybeMap`, `mapOrNull`, `when`, `maybeWhen`, `whenOrNull`). `copyWith`, equality, `toString` and JSON support are unaffected, and so are your own freezed classes.
- Set to `true` to get those methods back. Generated classes are then annotated plain `@freezed`, and follow any `freezed` options in your `build.yaml`. While this is `false`, the annotation overrides global `map`/`when` options for generated classes.
- Accepts `freezed_patterns` or `freezedPatterns`; a value that isn't `true` or `false` is an error.
- Why off: on a synthetic project with 150 object types and 60 queries and 60 mutations, leaving them out removed 37% of the generated lines and about a fifth of builder and analyzer time.
