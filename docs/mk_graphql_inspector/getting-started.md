# Getting Started

`mk_graphql_inspector` is an in-app traffic inspector for [`mk_graphql`](../mk_graphql/getting-started.md), in the spirit of Alice and Chucker. A `Link` records every GraphQL operation into a bounded in-memory store, and a small floating button opens a list and detail UI. Recording follows a runtime flag, so it can be enabled per user (see [Feature Flags](feature-flags.md)).

> Status: version 0.1.0, not published yet. In this repository it is a workspace package.

## Install

```yaml
dependencies:
  mk_graphql: ^1.7.0
  mk_graphql_inspector: ^0.1.0
```

## 1. Create the inspector and add its link

```dart
final enabled = ValueNotifier<bool>(false); // off by default

final inspector = MkGraphQLInspector(
  enabled: enabled,
  endpoint: 'https://api.example.com/graphql', // only used by "Copy cURL"
);

final client = GraphQLClient(
  url: 'https://api.example.com/graphql',
  interceptors: [inspector.link],
);
```

Constructor options: `enabled` (a `ValueListenable<bool>`; without it the inspector is always disabled), `redaction` (see [Redaction](redaction.md)), `maxEntries` (default 500), `clearOnDisable` (default `true`) and `endpoint`.

The link goes in `interceptors`, which run after the auth and `__typename` links and before the logger and the transport (see [Link Pipeline](../mk_graphql/links.md)). It sees the final document and the resolved headers. It can stay installed permanently: the flag is read on every request, and while it is off the link forwards traffic untouched.

## 2. Add the overlay

`InspectorOverlay` draws a draggable button above your app while the inspector is enabled. Put it in `MaterialApp.builder` and pass the app's navigator key, because the builder sits above the `Navigator`:

```dart
final navKey = GlobalKey<NavigatorState>();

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

With `auto_route` use the router's own key instead: `navigatorKey: appRouter.navigatorKey`. Without a `navigatorKey` the overlay falls back to the nearest enclosing navigator and does nothing if there is none.

The button shows a badge with the number of recorded calls. Drag it to move it; `initialAlignment` sets where it starts.

## 3. Or open it yourself

```dart
ElevatedButton(
  onPressed: () => inspector.open(context),
  child: const Text('Traffic'),
);
```

`open` pushes the list page on the root navigator (pass `rootNavigator: false` for the nearest one). It does nothing while the inspector is disabled. You can also push `InspectorListPage(inspector: inspector)` or `InspectorDetailPage` directly.

## The screens

- **List**: newest calls first, with a status indicator, operation type and name. Search by operation name, filter by `query`/`mutation`/`subscription` and by ok/error/pending, and clear everything with the trash button.
- **Detail**: three tabs. *Overview* has the status, HTTP status, timings and any error. *Request* has the document, variables and headers. *Response* has `data`, GraphQL errors and, for subscriptions, the received events.
- **Export**: the detail page can copy the call as a `curl` command or as JSON. Both are built from the already-redacted data. The cURL command always uses `POST` and the `endpoint` you configured (a placeholder URL otherwise).

## Under any host

The UI is self-contained. It works under an SDK `MaterialApp`, a `material_ui` app, a `CupertinoApp` or a bare `WidgetsApp`; whatever the host lacks (directionality, media query, overlay, Material localizations, theme) is supplied internally. The theme follows the host only for SDK Material hosts, otherwise a Material 3 theme is used, light or dark by platform brightness.

## Cleaning up

```dart
inspector.dispose(); // stops listening to the flag, releases the store
enabled.dispose();   // the inspector never disposes a flag you gave it
```

## Not recorded

Responses served from the `mk_graphql` cache never reach the link, so cache hits do not appear. Only operations that go through the link pipeline are recorded.
