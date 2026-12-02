import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gql/ast.dart' show OperationType;
import 'package:material_ui/material_ui.dart';
import 'package:mk_graphql_inspector/mk_graphql_inspector.dart';

/// The inspector UI is self-contained; this proves it under the same
/// `material_ui` host the example app uses (no network, no Hive).
void main() {
  final overlayButton = find.byKey(const Key('inspector-overlay-button'));

  testWidgets('works under a material_ui MaterialApp host', (t) async {
    final flag = ValueNotifier<bool>(false);
    final navKey = GlobalKey<NavigatorState>();
    final inspector = MkGraphQLInspector(
      enabled: flag,
      endpoint: 'https://graphql.anilist.co',
    );
    addTearDown(() {
      inspector.dispose();
      flag.dispose();
    });

    final clip = <String>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clip.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await t.pumpWidget(
      MaterialApp(
        navigatorKey: navKey,
        builder: (context, child) => InspectorOverlay(
          inspector: inspector,
          navigatorKey: navKey,
          child: child!,
        ),
        home: const Scaffold(body: Center(child: Text('home'))),
      ),
    );

    // Flag off: nothing is shown.
    expect(overlayButton, findsNothing);

    // Flag on, with one recorded call (the store is populated directly).
    inspector.store.begin(
      (id) => InspectedCall(
        id: id,
        operationName: 'GetThing',
        operationType: OperationType.query,
        document: 'query GetThing { field }',
        variables: const {'a': 1},
        requestHeaders: const {'Authorization': '***'},
        startedAt: DateTime(2026, 1, 2, 3, 4, 5),
      ),
    );
    flag.value = true;
    await t.pump();
    expect(overlayButton, findsOneWidget);

    await t.tap(overlayButton);
    await t.pumpAndSettle();
    expect(find.byType(InspectorListPage), findsOneWidget);

    await t.tap(find.text('GetThing'));
    await t.pumpAndSettle();
    expect(find.byType(InspectorDetailPage), findsOneWidget);

    await t.tap(find.byTooltip('Copy cURL'));
    await t.pump();
    await t.pump();
    expect(clip, hasLength(1));
    expect(clip.single, contains('https://graphql.anilist.co'));
    expect(t.takeException(), isNull);

    // Turning the flag off while a page is open must not throw either.
    flag.value = false;
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });
}
