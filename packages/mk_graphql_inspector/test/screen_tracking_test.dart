// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gql/language.dart';
import 'package:gql_exec/gql_exec.dart';
import 'package:mk_graphql_inspector/mk_graphql_inspector.dart';

Request _req(String name) => Request(
  operation: Operation(
    document: parseString('query $name { x }'),
    operationName: name,
  ),
);

Stream<Response> _ok(Request r) =>
    Stream.value(const Response(data: {'x': 1}, response: <String, dynamic>{}));

void main() {
  group('InspectorScreenTracker', () {
    test('starts a new visit per screen change only', () {
      final t = InspectorScreenTracker();
      expect(t.current, isNull);
      t.setScreen('Home');
      final home = t.current!;
      t.setScreen('Home');
      expect(t.current, same(home), reason: 'same screen is the same visit');
      t.setScreen('Details');
      expect(t.current!.name, 'Details');
      expect(t.current!.id, greaterThan(home.id));
      t.setScreen('Home');
      expect(t.current!.id, isNot(home.id), reason: 'coming back is a visit');
    });

    test('ignores blank names and trims', () {
      final t = InspectorScreenTracker()..setScreen('  Cart ');
      expect(t.current!.name, 'Cart');
      t.setScreen('   ');
      expect(t.current!.name, 'Cart');
    });
  });

  group('InspectorLink', () {
    test('stamps each call with the current screen visit', () async {
      final store = InspectorStore();
      final tracker = InspectorScreenTracker()..setScreen('Home');
      final link = InspectorLink(
        store: store,
        isEnabled: () => true,
        currentScreen: () => tracker.current,
      );
      await link.request(_req('A'), _ok).drain<void>();
      final homeVisit = tracker.current!.id;
      tracker.setScreen('Details');
      await link.request(_req('B'), _ok).drain<void>();
      final calls = store.calls;
      expect(calls.first.operationName, 'B');
      expect(calls.first.screen, 'Details');
      expect(calls.last.screen, 'Home');
      expect(calls.last.visitId, homeVisit);
      expect(calls.first.visitId, isNot(homeVisit));
    });

    test('screen names are redacted like other text', () async {
      final store = InspectorStore();
      final tracker = InspectorScreenTracker()
        ..setScreen('/reset?token=abc123&step=2');
      final link = InspectorLink(
        store: store,
        isEnabled: () => true,
        currentScreen: () => tracker.current,
      );
      await link.request(_req('A'), _ok).drain<void>();
      final screen = store.calls.single.screen!;
      expect(screen, isNot(contains('abc123')));
      expect(screen, contains('step=2'));
    });

    test(
      'a throwing screen callback leaves the call without a screen',
      () async {
        final store = InspectorStore();
        final link = InspectorLink(
          store: store,
          isEnabled: () => true,
          currentScreen: () => throw StateError('boom'),
        );
        final responses = await link.request(_req('A'), _ok).toList();
        expect(responses, hasLength(1));
        expect(store.calls.single.screen, isNull);
      },
    );
  });

  group('navigatorObserver', () {
    testWidgets('follows pushes and pops, ignores dialogs and own pages', (
      t,
    ) async {
      final flag = ValueNotifier<bool>(true);
      final inspector = MkGraphQLInspector(enabled: flag);
      addTearDown(inspector.dispose);
      final navKey = GlobalKey<NavigatorState>();
      await t.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          navigatorObservers: [inspector.navigatorObserver()],
          routes: {
            '/': (_) => const Text('home'),
            '/details': (_) => const Text('details'),
          },
        ),
      );
      expect(inspector.screens.current!.name, 'Home');
      final first = inspector.screens.current!.id;

      navKey.currentState!.pushNamed('/details');
      await t.pumpAndSettle();
      expect(inspector.screens.current!.name, '/details');

      showDialog<void>(
        context: navKey.currentContext!,
        builder: (_) => const Text('dialog'),
      );
      await t.pumpAndSettle();
      expect(inspector.screens.current!.name, '/details');
      navKey.currentState!.pop();
      await t.pumpAndSettle();
      expect(inspector.screens.current!.name, '/details');

      inspector.open(navKey.currentContext!);
      await t.pumpAndSettle();
      expect(find.byType(InspectorListPage), findsOneWidget);
      expect(inspector.screens.current!.name, '/details');
      navKey.currentState!.pop();
      await t.pumpAndSettle();
      expect(inspector.screens.current!.name, '/details');

      navKey.currentState!.pop();
      await t.pumpAndSettle();
      expect(inspector.screens.current!.name, 'Home');
      expect(inspector.screens.current!.id, isNot(first));
    });

    test('setScreen sets the screen by hand', () {
      final inspector = MkGraphQLInspector();
      addTearDown(inspector.dispose);
      inspector.setScreen('Checkout');
      expect(inspector.screens.current!.name, 'Checkout');
    });
  });
}
