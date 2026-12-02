## 0.1.0

- **Feature**: `MkGraphQLInspector`, driven by a runtime feature flag (`enabled`, a `ValueListenable<bool>`): recording and the overlay switch on and off while the app runs, and the recorded calls are discarded when the flag turns off (`clearOnDisable`).
- **Feature**: `InspectorLink` records every operation that reaches the link pipeline. Add it with `GraphQLClient(interceptors: [inspector.link])` (needs `mk_graphql` 1.7.0 or later).
- **Feature**: a capped, memory-only `InspectorStore` (`maxEntries`, default 500, oldest dropped first). Nothing is persisted.
- **Feature**: capture-time redaction (`InspectorRedaction`) of sensitive headers, variables, response data, URLs and error text, before anything is stored.
- **Feature**: copy a call as a cURL command or as JSON (`toCurl`, `toJson`).
- **Feature**: `InspectorOverlay` (a floating button) plus list and detail pages with search and filters, and `inspector.open(context)` to open the UI yourself. The UI is self-contained: it works under an SDK `MaterialApp`, a `material_ui` app, a `CupertinoApp` or a bare `WidgetsApp`.
