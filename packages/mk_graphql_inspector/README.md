# mk_graphql_inspector

[![license](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

An in-app GraphQL traffic inspector for [`mk_graphql`](https://github.com/kishormainali/mk_graphql/tree/main/packages/mk_graphql), in the spirit of Alice and Chucker. A `Link` records every operation into a bounded in-memory store, and a floating button opens a list and detail UI with search, filters, and cURL/JSON export. Recording is driven by a runtime feature flag, so it can be on for internal users and off for everyone else.

**Status: 0.1.0, not published yet.** Use it from this repository's workspace.

## Install

```yaml
dependencies:
  mk_graphql: ^1.7.0
  mk_graphql_inspector: ^0.1.0
```

## Quick start

```dart
final flag = ValueNotifier<bool>(false); // fed by remote config, default off
final navKey = GlobalKey<NavigatorState>();

final inspector = MkGraphQLInspector(
  enabled: flag,
  endpoint: 'https://api.example.com/graphql', // for "Copy cURL"
);

final client = GraphQLClient(
  url: 'https://api.example.com/graphql',
  interceptors: [inspector.link],
);

MaterialApp(
  navigatorKey: navKey,
  builder: (context, child) => InspectorOverlay(
    inspector: inspector,
    navigatorKey: navKey,
    child: child!,
  ),
  home: const HomePage(),
);
```

Flip `flag.value` at any time: the overlay appears and recording starts, or the overlay disappears and the recorded calls are discarded. You can also open the UI yourself with `inspector.open(context)`.

## Documentation

- [Getting Started](https://github.com/kishormainali/mk_graphql/blob/main/docs/mk_graphql_inspector/getting-started.md)
- [Feature Flags](https://github.com/kishormainali/mk_graphql/blob/main/docs/mk_graphql_inspector/feature-flags.md): per-user switching, defaults, pinning and proxy notes
- [Redaction](https://github.com/kishormainali/mk_graphql/blob/main/docs/mk_graphql_inspector/redaction.md): what is masked, and what is not

## Limitations

- **Cache hits are not recorded.** Only operations that reach the link pipeline appear; responses served from the `mk_graphql` cache do not.
- **Memory only.** Nothing is persisted. The store is capped (`maxEntries`, default 500, oldest dropped first).
- **Redaction is best effort.** Secrets are masked at capture time using key and header name rules; see the redaction doc for what it cannot catch.
- **Self-contained UI.** The UI is built on the Flutter SDK's Material and supplies whatever the host lacks, so it works under an SDK `MaterialApp`, a `material_ui` app, a `CupertinoApp` or a bare `WidgetsApp`. The theme follows the host only for SDK Material hosts; otherwise a Material 3 theme is used, light or dark by platform brightness.
- **Not a transport tool.** It does not change how requests are sent; for SSL pinning and proxying see `mk_graphql`'s [SSL pinning](https://github.com/kishormainali/mk_graphql/blob/main/docs/mk_graphql/ssl-pinning.md) and [debug proxy](https://github.com/kishormainali/mk_graphql/blob/main/docs/mk_graphql/debug-proxy.md) docs.
