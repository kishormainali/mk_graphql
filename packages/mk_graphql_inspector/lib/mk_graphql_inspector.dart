/// In-app GraphQL traffic inspector for `mk_graphql`.
///
/// A link records every operation that reaches the `mk_graphql` pipeline into
/// a bounded, memory-only store, with secrets masked at capture time. A
/// floating overlay opens a list and detail UI with search, filters and
/// cURL/JSON export. Recording is driven by a runtime feature flag.
///
/// Quick start: create a `MkGraphQLInspector` with an `enabled` flag, pass
/// `inspector.link` to `GraphQLClient(interceptors: [...])`, and wrap the app
/// in an `InspectorOverlay` (for example through `MaterialApp.builder`). See
/// the package README for a complete example.
library;

export 'src/model/inspected_call.dart';
export 'src/store/inspector_store.dart';
export 'src/screen/screen_tracker.dart'
    show InspectorScreenTracker, InspectorScreenVisit;
export 'src/redaction/inspector_redaction.dart';
export 'src/link/inspector_link.dart';
export 'src/mk_graphql_inspector.dart';
export 'src/export/call_export.dart' show toCurl, toJson;
export 'src/ui/inspector_detail_page.dart';
export 'src/ui/inspector_list_page.dart';
export 'src/ui/inspector_overlay.dart';
export 'src/ui/inspector_theme.dart' show InspectorThemeMode;
