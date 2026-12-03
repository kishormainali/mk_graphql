# mk_graphql_inspector

[![pub package](https://img.shields.io/pub/v/mk_graphql_inspector.svg)](https://pub.dev/packages/mk_graphql_inspector)
[![license](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

An in-app GraphQL traffic inspector for [`mk_graphql`](https://github.com/kishormainali/mk_graphql/tree/main/packages/mk_graphql), in the spirit of Alice and Chucker. A `Link` records every operation into a bounded in-memory store, grouped by the screen that made it, and a floating handle opens a timeline of each screen visit, a per-screen summary and a detail view with cURL/JSON export. Recording is driven by a runtime feature flag, so it can be on for internal users and off for everyone else.

## Install

```yaml
dependencies:
  mk_graphql: ^1.7.0
  mk_graphql_inspector: ^0.1.0
```

Requires Flutter 3.50 or later (Dart 3.14). The UI is built on [`material_ui`](https://pub.dev/packages/material_ui), Flutter's Material library outside the SDK; `mk_graphql` itself still supports Flutter 3.47.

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
  navigatorObservers: [inspector.navigatorObserver()], // group calls by screen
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
- **Self-contained UI.** Built on `material_ui` with its own graphite surfaces. It follows your app's theme: dark when the app is dark, with the app's primary colour as its accent when readable (`themeMode` overrides this). It supplies whatever the host lacks and needs no icon font, so it works under an SDK `MaterialApp`, a `material_ui` app, a `CupertinoApp` or a bare `WidgetsApp`. Phones get cards and a bottom sheet; screens from 840 wide get a list with a detail panel beside it. Visits collapse with a tap on their header, and *Type* and *Status* menus filter the list.
- **Screens come from navigators.** Calls are grouped by screen only for navigators that have `inspector.navigatorObserver()`, or after `inspector.setScreen(...)`. Nested navigators need their own observer.
- **Not a transport tool.** It does not change how requests are sent; for SSL pinning and proxying see `mk_graphql`'s [SSL pinning](https://github.com/kishormainali/mk_graphql/blob/main/docs/mk_graphql/ssl-pinning.md) and [debug proxy](https://github.com/kishormainali/mk_graphql/blob/main/docs/mk_graphql/debug-proxy.md) docs.
