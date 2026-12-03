# Redaction

Secrets are masked **when a call is captured**, before anything is stored. The store, the UI, "Copy cURL" and "Copy JSON" only ever see redacted data, and the real request objects are never modified.

```dart
final inspector = MkGraphQLInspector(
  enabled: flag,
  redaction: const InspectorRedaction(
    headerNames: {...InspectorRedaction.defaultHeaderNames, 'x-session'},
    keyFragments: {...InspectorRedaction.defaultKeyFragments, 'ssn'},
    mask: '***',
  ),
);
```

## What is redacted

| Where | Rule |
|---|---|
| Request headers | Values of `Authorization`, `Cookie` and `Set-Cookie` are masked, plus any header whose name contains a key fragment (`Proxy-Authorization`, `X-Auth-Token`, `X-Api-Key`). |
| Variables | Any key containing a fragment has its value masked, at any depth. |
| Response data and GraphQL errors | Same key rule, at any depth. |
| Document literals | Literal values of sensitive arguments, object fields and variable defaults are masked, for example `login(password: "hunter2")` or `$token: String = "x"`. Variable references (`password: $password`) are left alone. |
| Error text | Transport error messages are scrubbed: `Bearer`/`Basic` credentials, `key=value` and `key: value` pairs with sensitive keys, URL userinfo, sensitive URL query parameters and JWT-looking tokens. Long text is truncated after scrubbing. |

Matching is case-insensitive and ignores `-`, `_` and spaces, so `X-Api-Key`, `x_api_key` and `apiKey` are the same key.

## Defaults

- `defaultHeaderNames`: `authorization`, `cookie`, `set-cookie`.
- `defaultKeyFragments`: `password`, `token`, `secret`, `authorization`, `apikey`, `api_key`, `api-key`, `api key`.
- `mask`: `***`.

Fragments match by substring, so `accessToken`, `refresh_token` and `clientSecret` are masked. A key such as `tokenCount` is masked too. If a default fragment is too broad for your schema, pass your own `keyFragments` without it.

## Customizing

`headerNames` and `keyFragments` replace the defaults when given. Spread the default sets, as above, to extend rather than replace them. The same `InspectorRedaction` exposes `headers`, `json`, `text` and `document` if you want to reuse the rules elsewhere.

Redaction also bounds what it copies: nesting deeper than 20 levels, more than 50,000 values in one structure, and cycles become placeholder strings. It never throws.

## Limitations

Redaction is a best-effort safety net, not a guarantee. Review it against your own API before enabling the inspector for real users.

- **Arbitrary objects.** A value that is not a map, list or primitive is converted with `toString()` and the text is kept as is. Secrets inside that text are not masked.
- **Enum literals.** In a document, a sensitive argument given as an enum literal (`token: SOMETHING`) is not masked. Strings, numbers, lists and objects are.
- **Comments.** GraphQL `#` comments are not scrubbed (the printed document normally has none).
- **Non-sensitive keys.** A secret under a key that matches no fragment, or sent as a header with an unusual name, is not detected. Extend `keyFragments` and `headerNames`.
- **Free text.** Scrubbing error text is pattern-based and can miss secrets in unusual formats.
- **Endpoint in cURL.** The endpoint you configure is scrubbed of sensitive query parameters, so the exported command may need the real credential added before it runs.

## Storage

The store is in memory only. Nothing is written to disk and nothing survives a restart. It is capped at `maxEntries` calls (default 500, oldest dropped first) and at 200 events per subscription call. Turning the flag off clears it by default (see [Feature Flags](feature-flags.md)).
