import 'package:material_ui/material_ui.dart';
// Most apps still use the SDK's Material, so one host test runs under it.
// ignore: deprecated_member_use
import 'package:flutter/material.dart' as sdk;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mk_graphql_inspector/mk_graphql_inspector.dart';
import 'package:mk_graphql_inspector/src/ui/inspector_theme.dart';

import 'inspector_ui_test.dart'
    show Harness, begin, filter, overlayButton, selectFilter;

Widget bareApp(Harness h) => WidgetsApp(
  color: const Color(0xFF000000),
  navigatorKey: h.navKey,
  builder: (context, child) => InspectorOverlay(
    inspector: h.inspector,
    navigatorKey: h.navKey,
    child: child!,
  ),
  onGenerateRoute: (_) => PageRouteBuilder<void>(
    pageBuilder: (_, _, _) => const Center(child: Text('home')),
  ),
);

void mockClipboard(WidgetTester t, void Function(String) onText) {
  t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'Clipboard.setData') {
        onText((call.arguments as Map)['text'] as String);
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
}

Future<void> walkThrough(WidgetTester t, Harness h, List<String> clip) async {
  mockClipboard(t, clip.add);
  final c = begin(h.inspector, 'GetThing', variables: {'a': 1});
  await t.pump();
  await t.tap(overlayButton);
  await t.pumpAndSettle();
  expect(find.byType(InspectorListPage), findsOneWidget);
  await t.tap(find.text('GetThing'));
  await t.pumpAndSettle();
  expect(find.byType(InspectorCallView), findsOneWidget);
  await t.tap(find.text('Request'));
  await t.pumpAndSettle();
  expect(find.textContaining('"a": 1'), findsOneWidget);
  await t.tap(find.byTooltip('Copy cURL'));
  await t.pump();
  await t.pump();
  expect(clip.single, toCurl(c, endpoint: 'https://<your-endpoint>/graphql'));
  expect(find.text('Copied cURL'), findsOneWidget);
  expect(t.takeException(), isNull);
}

void main() {
  testWidgets('bare WidgetsApp host: full flow without Material ancestors', (
    t,
  ) async {
    final h = Harness();
    await t.pumpWidget(bareApp(h));
    await walkThrough(t, h, []);
  });

  testWidgets('SDK MaterialApp host: full flow', (t) async {
    final h = Harness();
    await t.pumpWidget(
      sdk.MaterialApp(
        navigatorKey: h.navKey,
        builder: (context, child) => InspectorOverlay(
          inspector: h.inspector,
          navigatorKey: h.navKey,
          child: child!,
        ),
        home: const sdk.Scaffold(body: Text('home')),
      ),
    );
    await walkThrough(t, h, []);
  });

  testWidgets('SDK MaterialApp host: filter dropdowns open and filter', (
    t,
  ) async {
    final h = Harness();
    begin(h.inspector, 'AQuery');
    await t.pumpWidget(
      sdk.MaterialApp(
        navigatorKey: h.navKey,
        builder: (context, child) => InspectorOverlay(
          inspector: h.inspector,
          navigatorKey: h.navKey,
          child: child!,
        ),
        home: const sdk.Scaffold(body: Text('home')),
      ),
    );
    await t.tap(overlayButton);
    await t.pumpAndSettle();
    await selectFilter(t, 'mutation');
    expect(find.text('AQuery'), findsNothing);
    await t.tap(filter('status'));
    await t.pumpAndSettle();
    expect(filter('pending'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('host with only Directionality and MediaQuery', (t) async {
    final h = Harness();
    await t.pumpWidget(
      Directionality(
        textDirection: TextDirection.rtl,
        child: MediaQuery(
          data: const MediaQueryData(size: Size(400, 800)),
          child: Navigator(
            key: h.navKey,
            onGenerateRoute: (_) => PageRouteBuilder<void>(
              pageBuilder: (_, _, _) => InspectorOverlay(
                inspector: h.inspector,
                navigatorKey: h.navKey,
                child: const Center(child: Text('home')),
              ),
            ),
          ),
        ),
      ),
    );
    await walkThrough(t, h, []);
  });

  testWidgets('pages render with no ancestors at all', (t) async {
    final h = Harness();
    final c = begin(h.inspector, 'Solo');
    await t.pumpWidget(InspectorListPage(inspector: h.inspector));
    expect(find.text('Solo'), findsOneWidget);
    await t.pumpWidget(InspectorDetailPage(inspector: h.inspector, call: c));
    expect(find.text('Request'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('bare host follows platform brightness', (t) async {
    final h = Harness();
    t.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(t.platformDispatcher.clearAllTestValues);
    await t.pumpWidget(InspectorListPage(inspector: h.inspector));
    final ctx = t.element(find.byType(Scaffold));
    expect(Theme.of(ctx).brightness, Brightness.dark);
  });

  testWidgets('inspector keeps its own look under a themed MaterialApp', (
    t,
  ) async {
    final h = Harness();
    begin(h.inspector, 'Themed');
    final scheme = ColorScheme.fromSeed(seedColor: Colors.red);
    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData(colorScheme: scheme),
        navigatorKey: h.navKey,
        builder: (c, child) => InspectorOverlay(
          inspector: h.inspector,
          navigatorKey: h.navKey,
          child: child!,
        ),
        home: const SizedBox(),
      ),
    );
    final button = t.widget<Material>(overlayButton);
    expect(button.color, InspectorPalette.light.raised);
    await t.tap(overlayButton);
    await t.pumpAndSettle();
    final ctx = t.element(find.byType(Scaffold));
    expect(Theme.of(ctx).colorScheme.primary, isNot(scheme.primary));
    expect(Theme.of(ctx).colorScheme.primary, InspectorPalette.light.accent);
  });

  testWidgets('overlay button exposes a semantics label', (t) async {
    final handle = t.ensureSemantics();
    final h = Harness();
    begin(h.inspector, 'A');
    begin(h.inspector, 'B');
    await t.pumpWidget(bareApp(h));
    expect(find.bySemanticsLabel('Open inspector, 2 requests'), findsOneWidget);
    handle.dispose();
  });
}
