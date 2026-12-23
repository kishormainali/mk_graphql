## Unreleased

- **Perf**: redaction checks each distinct key once per response instead of once per occurrence.

## 0.1.1

- **Dependencies**: raised the minimum `material_ui` to 1.13.0; no API changes.

## 0.1.0

- **Requirement**: Flutter 3.50 or later (Dart 3.14). The UI is built on `material_ui`.

- **Feature**: `MkGraphQLInspector`, driven by a runtime feature flag (`enabled`, a `ValueListenable<bool>`): recording and the overlay switch on and off while the app runs, and the recorded calls are discarded when the flag turns off (`clearOnDisable`).
- **Feature**: `InspectorLink` records every operation that reaches the link pipeline. Add it with `GraphQLClient(interceptors: [inspector.link])` (needs `mk_graphql` 1.7.0 or later).
- **Feature**: a capped, memory-only `InspectorStore` (`maxEntries`, default 500, oldest dropped first). Nothing is persisted.
- **Feature**: capture-time redaction (`InspectorRedaction`) of sensitive headers, variables, response data, URLs and error text, before anything is stored.
- **Feature**: copy a call as a cURL command or as JSON (`toCurl`, `toJson`).
- **Feature**: screen tracking. Add `inspector.navigatorObserver()` to a navigator (or call `inspector.setScreen`) and every call records the screen visit that made it.
- **Feature**: `InspectorOverlay` (a draggable handle with a status dot and the call count) and `inspector.open(context)`. The list page opens with the number of calls, the failures and the p95 duration, then a *Timeline* of calls grouped per screen visit, drawn as a waterfall, and a *Screens* summary. Phones get cards and a bottom sheet, wide screens a list with a detail panel beside it; the detail page shows the call's duration, status and place on its visit's timeline, then its request, response and events. Each visit collapses with a tap on its header, and two menus filter the list: *Type* (any of query, mutation, subscription) and *Status* (all, failed or pending). The UI follows the app's theme (dark when the app is dark, the app's primary as accent when readable), `themeMode` (`InspectorThemeMode.app`, `system`, `light` or `dark`) overrides it, and it works under an SDK `MaterialApp`, a `material_ui` app, a `CupertinoApp` or a bare `WidgetsApp`.
