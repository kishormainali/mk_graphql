# mk_graphql_inspector

[![license](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

An in-app GraphQL traffic inspector for [`mk_graphql`](../mk_graphql), in the spirit of Alice and Chucker. It can be switched on and off at runtime by feature flags.

**Status: in development (0.1.0).** This version is an empty scaffold with no public API yet, and the package is not published.

## UI hosting

The inspector UI (`InspectorOverlay`, `InspectorListPage`, `InspectorDetailPage`) is self-contained. It works under an SDK `MaterialApp`, a `material_ui` app, a `CupertinoApp` or a bare `WidgetsApp`: whatever the host lacks (directionality, media query, overlay, Material localizations, theme) is supplied internally. The theme follows the host only for SDK Material hosts; otherwise a Material 3 theme is used, light or dark by platform brightness.
