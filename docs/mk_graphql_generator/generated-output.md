# Generated Output & Model Sharing

## File layout

For a schema at `lib/graphql/schema.graphql` and operations in `lib/graphql/operations.graphql`:

```
lib/graphql/
├── schema.graphql
├── operations.graphql
└── generated/
    ├── enums/
    │   └── enums.dart                  # every schema enum
    ├── inputs/
    │   └── inputs.dart                 # every schema input type
    ├── models/
    │   └── models.dart                 # every schema object type (Query/Mutation/Subscription excluded), union and interface
    ├── schema.gql.dart                 # exports enums, inputs and models; schema operations if enabled
    ├── operations.gql.dart             # everything generated from operations.graphql
    └── operations.gql.freezed.dart     # its parts (`.gql.g.dart` too)
```

Each `.graphql`/`.gql` file produces **one library**, `generated/{fileName}.gql.dart` beside it. It declares every `Vars`, model, `Req` and fragment class of that file plus its `GraphQLClient` extension, and re-exports the shared enums and inputs. That one import is all you need to run its operations. The schema-wide `{Type}Model` classes come from the schema library, `schema.gql.dart`.

The schema file additionally produces `enums/enums.dart`, `inputs/inputs.dart` and `models/models.dart` (the last only if [`schema_operations`](configuration.md#schema_operations) leaves any models); they and the schema library are written to [`shared_dir`](configuration.md#shared_dir). Parts are only emitted for a library that has classes.

The set of output files depends only on input paths and `build.yaml`, never on file contents, so `dart run build_runner watch` picks up added or removed operations, fragments, files and schema types. Restart it after changing `build.yaml`. Without `schema_path`, the schema file is looked up once, so create it before starting the build.

### Class names

Because a file is one library, class names are unique within it. Names built from operation and fragment names (`{Operation}Vars`, `{Operation}Model`, `{Operation}Req`, `{Fragment}Fragment`) are taken first; a nested selection class that would reuse one gets a number (`GetUserModel2` for `query Get { user { ... } }` next to `query GetUser`).

Across libraries, names can still meet. An operation called `User` declares `UserReq`, `UserVars` and `UserModel`, and so may the schema (a `User` type, a `user` root field). A file that imports both libraries and uses such a name needs a prefix:

```dart
import 'generated/operations.gql.dart';
import 'generated/schema.gql.dart' as schema;
```

A prefix doesn't separate extension methods. If both libraries define `client.user(...)`, name the extension: `schema.SchemaGraphQLClientExtension(client).user(...)`.

### Names

GraphQL names are turned into camelCase fields and PascalCase classes, with the original kept for JSON. A name Dart can't use there gets a `g` prefix: keywords (`class` → `gClass`), members every class has (`hashCode` → `gHashCode`) and, for client methods and their parameters, what `GraphQLClient` already uses (`$headers` → `gHeaders`). Names that would become the same are numbered (`id`, `_id` → `id`, `id2`).

### Descriptions and deprecations

The schema's descriptions become doc comments, and `@deprecated(reason: ...)` becomes `@Deprecated(...)`, on enums, inputs, schema models and the fields of operation results.

## Input types

- A field, argument or variable with a default value is optional. The default is generated in Dart where it can be (scalars, enums, lists of them); otherwise the value is left out of the request and the server applies its default.
- An optional field left `null` is omitted from the request; see below for sending `null`.
- An input marked `@oneOf` asserts, in debug mode, that exactly one field is set.
- `Upload` fields take an `Upload` (a dio `MultipartFile`), at any depth.

### Sending an explicit `null`

Many servers read a missing field as "leave it" and `null` as "clear it". To send `null`, name the field in `explicitNulls`, which every input, `Vars` class and client method with optional fields has:

```dart
await client.updateUser(id: '1', explicitNulls: {UpdateUserVarsNullable.avatar});

// With Dart 3.10 or later, and inside an input object:
await client.saveUser(input: UserInput(id: '1', explicitNulls: {.avatar}));
```

- The fields are an enum, `{Class}Nullable`, so only those the schema lets be `null` can be named.
- A named field is sent as `null` even if it has a value or a default. After `copyWith(avatar: ...)`, also pass `explicitNulls: const {}` to send the new value.
- `@oneOf` inputs don't have it: their fields can't be `null`.

## Unions and interfaces

A selection with fragments on particular types becomes a sealed class with one class per selected type, so it can be `switch`ed on. A fragment on another interface (`... on Node`) applies to each type implementing it. Types not selected parse to an `...Unknown...` class with the common fields.

## Subscriptions

A `subscription` operation (from a `.graphql` file, or a field of the schema's `Subscription` type) generates the same `Req`/`Vars`/model classes as a query, but its client extension has a single `Stream<Model> name({...})` method — no `Future` form, no `refetch`. Pass `wsUrl`/`sseUrl` to `GraphQLClient` to use it; see [authentication](../mk_graphql/authentication.md#subscriptions).

## Schema-driven operations

Off by default. With [`schema_operations`](configuration.md#schema_operations) set to `all` or a list of fields, **each chosen field on `Query`, `Mutation` and `Subscription` in the schema** also gets a `{Field}Req`/`{Field}Vars` pair and `GraphQLClient` extension methods (`client.{field}(...)`, `client.{field}Stream(...)`, `client.refetch{Field}(...)`; a subscription gets the single stream method) in `schema.gql.dart`, with no field-level trimming. This is a convenience for ad-hoc calls; anything you hand-write a `.graphql` operation for gets the trimmed, operation-scoped model described below instead.

The extension methods return the field itself, typed with the schema's nullability (`Future<UserModel?> user(...)` for `user(id: ID!): User`).

The request's response data is a small wrapper holding that field, so that `null`, scalar, enum and list results parse and can be cached. You see it when you use the request class directly:

```dart
final UserData data = await client.future(
  UserReq(variables: const UserVars(id: '1')),
);
final user = data.user; // UserModel?
```

The wrapper is named `{Field}Data`, or `{Field}QueryData` if an enum or input already has that name. If it matches a class you import from elsewhere (a `theme` field gives `ThemeData`, which Flutter also has), hide it on the import: `import 'generated/schema.gql.dart' hide ThemeData;`.

## Response models are generated per operation

This is the important part to understand before you go looking for a `UserModel` class: **response models are never the shared, schema-wide `{Type}Model`.** Two operations that select different fields of the same GraphQL type inevitably have different requiredness/shape needs — one might select every required field, another might deliberately omit one — and a single shared class can't safely represent both (`fromJson` would either wrongly require a field one query never asked for, or wrongly allow null on a field the schema declares non-null for the other). So the generator always builds a class scoped to exactly the fields a given selection set asked for.

### Naming

A response class is named by its **path from the operation root**, not by the underlying GraphQL type. For:

```graphql
query GetCountryDetails($code: ID!) {
  country(code: $code) {
    code
    name
    continent {
      code
      name
    }
  }
}
```

the generator produces:

- `GetCountryDetailsModel` — the operation root (always generated, one per operation).
- `GetCountryDetailsCountryModel` — for the `country` selection.
- `GetCountryDetailsCountryContinentModel` — for the nested `continent` selection.

This guarantees no naming collision between operations, even when two operations select the exact same fields of the exact same type — each gets its own class. (The tradeoff: two operations with identical selections generate duplicate, but harmless, classes rather than one shared one — see [Fragments](#fragments-are-the-sanctioned-sharing-mechanism) for how to opt into sharing deliberately.)

### Requiredness comes from the schema, always

Even though the model is trimmed to selected fields, each field's `required` vs nullable annotation in the generated Dart class still reflects the **schema's** nullability for that field and for list elements (`[User]` is `List<...Model?>?`) — not whether every sibling required field happens to be selected. Selecting `id name` from a `User` where `email` is non-null in the schema but not selected simply omits `email` from the generated class entirely; it does not make the generated class more permissive than the schema, nor does it require a field you didn't ask for.

The exception is `@include`/`@skip`: a field carrying either directive, or selected only through a fragment that does, is nullable.

### Fragments are the sanctioned sharing mechanism

If you deliberately want two operations to share one response class, spread a **named fragment**:

```graphql
fragment UserFields on User {
  id
  name
}

query GetUser($id: ID!) {
  user(id: $id) { ...UserFields }
}

query GetViewer {
  viewer { ...UserFields }
}
```

Both operations get a `user`/`viewer` field typed as the single shared `UserFieldsFragment` class, declared once in the library of the file that declares the fragment. A fragment can only be spread by operations in that same file. Sharing applies when the fragment spread is the *entire* selection set (`{ ...UserFields }`) and carries no `@include`/`@skip`; mixing a spread with extra fields (`{ ...UserFields email }`) flattens everything (the fragment's fields plus the extra ones, with a directly-selected field winning over one contributed by the spread) into that operation's own scoped class instead of the fragment's — mixing selections should never silently lose or hide fields.

Fragment spreads are resolved transitively (a fragment spreading another fragment), and the wire document for a request automatically includes the text of every fragment it (transitively) spreads, so the server always receives valid, self-contained document text.

### What `models/models.dart` is for

The schema-wide `{Type}Model` classes are still generated — by default one per non-root object type in the schema, fewer or none if you set [`schema_operations`](configuration.md#schema_operations) to a list or `none` — all declared together in `models/models.dart` — because [schema-driven operations](#schema-driven-operations) and any code you write by hand need a way to reference "the full shape of a `User`". They are simply never used to deserialize a hand-written operation's trimmed response. A field that schema-driven operations never select (it needs an argument, or leads back to its own type) is nullable, whatever the schema says.

## Enums

Every schema enum becomes a `@JsonEnum()` Dart enum in `enums/enums.dart`. Constants are camelCase Dart identifiers with `@JsonValue` preserving the wire name, and each enum gets two helpers for converting to and from the wire value:

```dart
@JsonEnum()
enum UserRole {
  @JsonValue("ADMIN_USER")
  adminUser,
  @JsonValue("STANDARD_USER")
  standardUser;

  String get value => switch (this) {
    UserRole.adminUser => 'ADMIN_USER',
    UserRole.standardUser => 'STANDARD_USER',
  };

  static UserRole? fromString(String? value) => switch (value) {
    'ADMIN_USER' => UserRole.adminUser,
    'STANDARD_USER' => UserRole.standardUser,
    _ => null,
  };
}
```

- `role.value` is the wire string (`'ADMIN_USER'`); `toString()`/`name` are Dart's defaults (`UserRole.adminUser`/`adminUser`).
- `UserRole.fromString(...)` matches the **wire** value and returns `null` for `null` or an unknown value (e.g. a value the server added after you generated), so `fromString(role.value) == role`.
- A schema value that would clash with these members (`value`, `fromString`) is escaped with a `g` prefix — `gValue`, `gFromString` — like Dart keywords.
