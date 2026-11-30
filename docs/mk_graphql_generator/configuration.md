# Generator Configuration

Configure the builder via `build.yaml` at your project root:

```yaml
targets:
  $default:
    builders:
      mk_graphql_generator:
        options:
          schema_path: lib/api/schema.graphql
          shared_dir: lib/shared/generated
          cache: true
```

All options are optional.

## `schema_path`

Path (relative to the package root) to the GraphQL schema SDL file.

- **Default**: the generator scans `lib/` recursively for the first file literally named `schema.graphql` or `schema.gql`.
- Set this explicitly if your schema file doesn't live at the default location, or if you have multiple `.graphql` files and want to be unambiguous about which one is the schema.
- Accepts either key spelling: `schema_path` or `schemaPath`.

## `shared_dir`

Directory (relative to the project) where schema-wide artifacts are written: `enums/`, `inputs/`, `models/`, and the schema barrel file (`{schemaFileName}.gql.dart`, containing schema-driven `Req`/`Vars` classes and the `SchemaGraphQLClientExtension`).

- **Default**: a `generated/` folder next to the schema file (i.e. `dirname(schema_path)/generated`).
- Accepted key spellings: `shared_dir`, `sharedDir`, `shared_path`, `sharedPath`.
- An operation file's library (`generated/{fileName}.gql.dart`) always stays next to the `.graphql` file that defines the operations — `shared_dir` only affects the schema-wide artifacts.
- Set [`schema_path`](#schema_path) along with it if the schema file may not exist when the build starts.

## `cache`

- **Default**: `true`.
- The generator keeps a two-tier (in-memory + on-disk) cache keyed by input content, schema content and the options that affect output, so `build_runner watch` avoids re-generating files whose relevant inputs haven't changed.
- Set to `false` to always regenerate from scratch — useful when debugging the generator itself, or if you suspect a stale cache (though correctness bugs here should be reported, not worked around).

See [Architecture](architecture.md#caching) for how the cache key is computed.

## `schema_operations`

Which `Query`, `Mutation` and `Subscription` fields get [schema-driven operations](generated-output.md#schema-driven-operations).

```yaml
schema_operations: none              # no schema-wide requests or models
# schema_operations: [user, rename]  # only these fields
```

| Value | Generated |
|---|---|
| `all` (default, or `true`) | Requests, client methods and `{Type}Model` classes for the whole schema |
| `none` (or `false`, or `[]`) | None of those; `models/models.dart` is not written |
| A list of field names | Requests and client methods for those fields, and models for exactly the types their results can reach |

- Enums and inputs are always generated, and so is everything from your own `.graphql` operation files: their models never use the schema-wide ones.
- A name in a list matches a field of that name on any of the three root types. A name that matches none fails the schema file's build; errors in other files that follow from it go away once it is fixed.
- A reached union or interface brings all its members. A reached type no longer `implements` the model of a union or interface that nothing reaches.
- Turning this down removes classes: code that used `client.{field}(...)` or a `{Type}Model` that is no longer generated stops compiling.
- Accepts `schema_operations` or `schemaOperations`; any other value is an error.
- Why you might: on a synthetic project with 150 object types and 60 queries and 60 mutations, `none` cut builder time by 40% and `dart analyze` time by 29%, and a rebuild after adding a field to a type no operation selects fell from 9.5 s to 0.6 s (types operations do select were not measured).

## `freezed_patterns`

- **Default**: `false`. Generated freezed classes are annotated `@Freezed(map: FreezedMapOptions.none, when: FreezedWhenOptions.none)`, so freezed writes no `{Class}Patterns` extension (`map`, `maybeMap`, `mapOrNull`, `when`, `maybeWhen`, `whenOrNull`). `copyWith`, equality, `toString` and JSON support are unaffected, and so are your own freezed classes.
- Set to `true` to get those methods back. Generated classes are then annotated plain `@freezed`, and follow any `freezed` options in your `build.yaml`. While this is `false`, the annotation overrides global `map`/`when` options for generated classes.
- Accepts `freezed_patterns` or `freezedPatterns`; a value that isn't `true` or `false` is an error.
- Why off: on a synthetic project with 150 object types and 60 queries and 60 mutations, leaving them out removed 37% of the generated lines and about a fifth of builder and analyzer time.
