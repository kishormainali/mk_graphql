# mk_graphql_inspector example

Record every GraphQL call behind a runtime flag, group calls by screen, and open the inspector from a floating handle.

```dart
import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mk_graphql/mk_graphql.dart';
import 'package:mk_graphql_inspector/mk_graphql_inspector.dart';

// Feed this from remote config so the inspector can be on for some users only.
final inspectorFlag = ValueNotifier<bool>(false);

final inspector = MkGraphQLInspector(
  enabled: inspectorFlag,
  endpoint: 'https://graphql.anilist.co', // used by "Copy cURL"
);

final client = GraphQLClient(
  url: 'https://graphql.anilist.co',
  interceptors: [inspector.link],
);

final navKey = GlobalKey<NavigatorState>();

void main() {
  runApp(
    MaterialApp(
      navigatorKey: navKey,
      navigatorObservers: [inspector.navigatorObserver()],
      builder: (context, child) => InspectorOverlay(
        inspector: inspector,
        navigatorKey: navKey,
        child: child!,
      ),
      home: const Placeholder(),
    ),
  );
}
```

Turn the inspector on with `inspectorFlag.value = true`. A handle appears and every call that goes through `client` is recorded. Turning it off hides the handle and discards the recorded calls.

For a full app with a remote-config style toggle, SSL pinning and a debug proxy, see the [example app](https://github.com/kishormainali/mk_graphql/tree/main/example) in the repository.
