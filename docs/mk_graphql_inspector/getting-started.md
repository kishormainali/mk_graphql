# Getting Started

`mk_graphql_inspector` is an in-app traffic inspector for [`mk_graphql`](../mk_graphql/getting-started.md), in the spirit of Alice and Chucker. A `Link` records every GraphQL operation into a bounded in-memory store, and a small floating button opens a list and detail UI. Recording follows a runtime flag, so it can be enabled per user (see [Feature Flags](feature-flags.md)).

> Status: version 0.1.0, not published yet. In this repository it is a workspace package.

## Install

```yaml
dependencies:
  mk_graphql: ^1.7.0
  mk_graphql_inspector: ^0.1.0
```

Requires Flutter 3.50 or later (Dart 3.14). The UI is built on [`material_ui`](https://pub.dev/packages/material_ui), Flutter's Material library outside the SDK; `mk_graphql` itself still supports Flutter 3.47.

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

The handle shows a status dot and the number of recorded calls. The dot turns red once a call has failed and blue while one is running. Drag it to move it; `initialAlignment` sets where it starts.

## 3. Track screens

Add the inspector's navigator observer so every call is grouped by the screen that made it:

```dart
MaterialApp(
  navigatorObservers: [inspector.navigatorObserver()],
  // ...
);
```

With `auto_route`, pass it through the router config. auto_route asks for a fresh list per navigator, and an observer can belong to one navigator only, so create a new one each time:

```dart
MaterialApp.router(
  routerConfig: appRouter.config(
    navigatorObservers: () => [inspector.navigatorObserver()],
  ),
);
```

A screen is named after its `RouteSettings.name` (auto_route uses the route's name, such as `AnimeDetailsRoute`), falling back to the route's type. Dialogs and bottom sheets keep the screen below them, and the inspector's own pages are never counted. Each time a screen becomes the current one a new *visit* starts, so opening the same screen twice gives two groups. For navigation that does not go through a `Navigator` (tabs, page views, a custom router), set the screen yourself:

```dart
inspector.setScreen('Checkout');
```

Without screen tracking the inspector still records everything; the list is then a single flat timeline.

## 4. Or open it yourself

```dart
ElevatedButton(
  onPressed: () => inspector.open(context),
  child: const Text('Traffic'),
);
```

`open` pushes the list page on the root navigator (pass `rootNavigator: false` for the nearest one). It does nothing while the inspector is disabled. You can also push `InspectorListPage(inspector: inspector)` or `InspectorDetailPage` directly.

## The screens

The list page adapts to the screen. On phones each screen visit is a card and a call opens in a bottom sheet; from 840 logical pixels wide (tablets, desktop, web) calls are dense rows and the selected call shows in a panel beside the list. Both start with the number of calls, the failures and the 95th percentile duration of what the filters show.

- **Timeline**: calls grouped under the screen visit that made them, newest visit first. Each group lists its calls oldest first as a waterfall on the visit's own time axis, so you can see request order, overlap and the slow one at a glance. Every row shows the operation type (`Q`, `M`, `S`), a status dot, the duration and the HTTP status. Tap a visit's header to collapse it to one line with its call count, and tap again to expand it; collapsed visits stay collapsed as new calls arrive. Search by operation or screen name, and narrow the list with the two filter menus: *Type* lets you tick any of query, mutation and subscription (the button reads the one you picked, or how many), and *Status* picks one of all, failed or pending. Clear everything with the trash button.
- **Screens**: one row per screen with its number of visits, calls and failures, and its slowest call. Tap a screen to filter the timeline to it.
- **Detail** (sheet, panel, or `InspectorDetailPage` on its own): a summary with the status, the duration, the HTTP status and any transport error, plus the call's place on the timeline of its screen visit. Below it, *Request* has the endpoint, document, variables and headers, *Response* has `data` and GraphQL errors, and subscriptions get an *Events* tab with every received event.
- **Export**: the detail page can copy the call as a `curl` command or as JSON. Both are built from the already-redacted data. The cURL command always uses `POST` and the `endpoint` you configured (a placeholder URL otherwise).

## Under any host

The UI is built on `material_ui` and is self-contained: it uses its own graphite surfaces so a call reads the same in every app, but it follows your app's theme: it is dark when the app's theme is dark (whatever the platform setting), and it uses the app's primary colour as its accent when that colour is readable on its background (a contrast ratio of at least 3:1; otherwise it keeps its own blue). This holds on phones and wide screens alike. To choose instead, pass `themeMode`:

```dart
MkGraphQLInspector(
  enabled: enabled,
  themeMode: InspectorThemeMode.dark, // app (default), system, light or dark
);
```

`system` follows the platform brightness, and `light` and `dark` fix it; these three keep the inspector's own accent. With no theme above the inspector, `app` falls back to the platform brightness. It works under an SDK `MaterialApp`, a `material_ui` app, a `CupertinoApp` or a bare `WidgetsApp`; whatever else the host lacks (directionality, media query, overlay, `material_ui` localizations) is supplied internally. It draws its few icons itself, so it does not need the MaterialIcons font (`uses-material-design`).

## Cleaning up

```dart
inspector.dispose(); // stops listening to the flag, releases the store
enabled.dispose();   // the inspector never disposes a flag you gave it
```

## Not recorded

Responses served from the `mk_graphql` cache never reach the link, so cache hits do not appear. Only operations that go through the link pipeline are recorded.
