import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gql/ast.dart' show OperationType;
import 'package:mk_graphql_inspector/mk_graphql_inspector.dart';
import 'package:mk_graphql_inspector/src/ui/ui_helpers.dart' show TimingBar;

InspectedCall begin(
  MkGraphQLInspector i,
  String name, {
  OperationType type = OperationType.query,
  InspectedStatus status = InspectedStatus.pending,
  Map<String, Object?> variables = const {},
  Map<String, String> headers = const {},
  String? screen,
  int? visitId,
  DateTime? startedAt,
}) => i.store.begin(
  (id) => InspectedCall(
    id: id,
    operationName: name,
    operationType: type,
    document: '${type.name} $name { field }',
    variables: variables,
    requestHeaders: headers,
    startedAt: startedAt ?? DateTime(2026, 1, 2, 3, 4, 5),
    status: status,
    screen: screen,
    visitId: visitId,
  ),
);

class Harness {
  Harness({bool enabled = true, String? endpoint})
    : flag = ValueNotifier<bool>(enabled) {
    inspector = MkGraphQLInspector(enabled: flag, endpoint: endpoint);
  }
  final ValueNotifier<bool> flag;
  late final MkGraphQLInspector inspector;
  final navKey = GlobalKey<NavigatorState>();

  Widget app({bool overlay = true, Widget? home}) => MaterialApp(
    navigatorKey: navKey,
    builder: (context, child) => overlay
        ? InspectorOverlay(
            inspector: inspector,
            navigatorKey: navKey,
            child: child!,
          )
        : child!,
    home: home ?? const Scaffold(body: Center(child: Text('home'))),
  );
}

final overlayButton = find.byKey(const Key('inspector-overlay-button'));

/// Finds [f] inside the open call view (sheet or panel) only.
Finder inView(Finder f) =>
    find.descendant(of: find.byType(InspectorCallView), matching: f);

Finder filter(String label) => find.byKey(ValueKey('inspector-filter-$label'));

/// Picks [option] in the Type or Status dropdown, opening it first.
Future<void> selectFilter(WidgetTester t, String option) async {
  const types = {'query', 'mutation', 'subscription'};
  if (filter(option).evaluate().isEmpty) {
    await t.tap(filter(types.contains(option) ? 'type' : 'status'));
    await t.pumpAndSettle();
  }
  await t.tap(filter(option));
  await t.pumpAndSettle();
}

Future<void> openList(WidgetTester t, Harness h) async {
  await t.pumpWidget(h.app(home: InspectorListPage(inspector: h.inspector)));
}

void main() {
  group('overlay', () {
    testWidgets('hidden while disabled, follows the flag', (t) async {
      final h = Harness(enabled: false);
      await t.pumpWidget(h.app());
      expect(overlayButton, findsNothing);
      h.flag.value = true;
      await t.pump();
      expect(overlayButton, findsOneWidget);
      h.flag.value = false;
      await t.pump();
      expect(overlayButton, findsNothing);
      expect(find.text('home'), findsOneWidget);
    });

    testWidgets('badge shows call count and caps at 99+', (t) async {
      final h = Harness();
      await t.pumpWidget(h.app());
      expect(find.text('0'), findsOneWidget);
      begin(h.inspector, 'A');
      begin(h.inspector, 'B');
      await t.pump();
      expect(find.text('2'), findsOneWidget);
      for (var i = 0; i < 98; i++) {
        begin(h.inspector, 'C$i');
      }
      await t.pump();
      expect(find.text('99+'), findsOneWidget);
    });

    testWidgets('tap opens the list page via navigatorKey', (t) async {
      final h = Harness();
      begin(h.inspector, 'Hello');
      await t.pumpWidget(h.app());
      await t.tap(overlayButton);
      await t.pumpAndSettle();
      expect(find.byType(InspectorListPage), findsOneWidget);
      expect(find.text('Hello'), findsOneWidget);
    });

    testWidgets('hides while the inspector is open, returns after', (t) async {
      final h = Harness();
      begin(h.inspector, 'Hello');
      await t.pumpWidget(h.app());
      await t.tap(overlayButton);
      await t.pumpAndSettle();
      expect(overlayButton, findsNothing);
      await t.tap(find.text('Hello'));
      await t.pumpAndSettle();
      expect(overlayButton, findsNothing);
      h.navKey.currentState!
        ..pop()
        ..pop();
      await t.pumpAndSettle();
      expect(overlayButton, findsOneWidget);
    });

    testWidgets('tap without any navigator does nothing', (t) async {
      final h = Harness();
      await t.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(),
            child: Theme(
              data: ThemeData(),
              child: InspectorOverlay(
                inspector: h.inspector,
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
      await t.tap(overlayButton);
      await t.pump();
      expect(t.takeException(), isNull);
    });

    testWidgets('stays inside the screen when dragged to extremes', (t) async {
      final h = Harness();
      await t.pumpWidget(h.app());
      final screen = t.getRect(find.byType(MaterialApp));
      for (final d in const [
        Offset(5000, 5000),
        Offset(-9000, -9000),
        Offset(5000, -9000),
      ]) {
        await t.drag(overlayButton, d, warnIfMissed: false);
        await t.pump();
        final r = t.getRect(overlayButton);
        expect(screen.contains(r.topLeft), isTrue, reason: '$r');
        expect(r.right <= screen.right + 0.01, isTrue, reason: '$r');
        expect(r.bottom <= screen.bottom + 0.01, isTrue, reason: '$r');
      }
    });

    testWidgets('does not block taps outside its area', (t) async {
      final h = Harness();
      var taps = 0;
      await t.pumpWidget(
        h.app(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: TextButton(
                onPressed: () => taps++,
                child: const Text('under'),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('under'));
      expect(taps, 1);
    });

    testWidgets('keeps position proportional after resize', (t) async {
      final h = Harness();
      await t.pumpWidget(h.app());
      t.view.physicalSize = const Size(1200, 600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pump();
      final r = t.getRect(overlayButton);
      expect(r.right <= 1200.01 && r.bottom <= 600.01, isTrue);
    });
  });

  group('list page', () {
    testWidgets('shows newest first', (t) async {
      final h = Harness();
      begin(h.inspector, 'First');
      begin(h.inspector, 'Second');
      begin(h.inspector, 'Third');
      await openList(t, h);
      final tops = [
        'Third',
        'Second',
        'First',
      ].map((n) => t.getTopLeft(find.text(n)).dy).toList();
      expect(tops, [...tops]..sort());
    });

    testWidgets('search filters by name, case-insensitively', (t) async {
      final h = Harness();
      begin(h.inspector, 'GetUser');
      begin(h.inspector, 'ListPosts');
      await openList(t, h);
      await t.enterText(find.byKey(const Key('inspector-search')), 'user');
      await t.pump();
      expect(find.text('GetUser'), findsOneWidget);
      expect(find.text('ListPosts'), findsNothing);
    });

    testWidgets('type and status filters', (t) async {
      final h = Harness();
      begin(h.inspector, 'Q1', status: InspectedStatus.ok);
      begin(
        h.inspector,
        'M1',
        type: OperationType.mutation,
        status: InspectedStatus.graphqlError,
      );
      begin(
        h.inspector,
        'M2',
        type: OperationType.mutation,
        status: InspectedStatus.transportError,
      );
      begin(h.inspector, 'S1', type: OperationType.subscription);
      await openList(t, h);

      await selectFilter(t, 'mutation');
      expect(find.text('Q1'), findsNothing);
      expect(find.text('M1'), findsOneWidget);
      expect(find.text('M2'), findsOneWidget);
      expect(
        find.descendant(of: filter('type'), matching: find.text('Mutation')),
        findsOneWidget,
        reason: 'the button shows the choice',
      );

      await selectFilter(t, 'failed');
      expect(find.text('M1'), findsOneWidget);
      expect(find.text('M2'), findsOneWidget);
      expect(
        find.descendant(of: filter('status'), matching: find.text('Failed')),
        findsOneWidget,
      );

      await selectFilter(t, 'mutation');
      await selectFilter(t, 'pending');
      expect(find.text('S1'), findsOneWidget);
      expect(find.text('Q1'), findsNothing);

      await selectFilter(t, 'all');
      expect(find.text('Q1'), findsOneWidget);
      expect(find.text('M1'), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets('type menu stays open for several picks', (t) async {
      final h = Harness();
      begin(h.inspector, 'A');
      await openList(t, h);
      await selectFilter(t, 'query');
      expect(filter('mutation'), findsOneWidget, reason: 'still open');
      await selectFilter(t, 'mutation');
      expect(
        find.descendant(of: filter('type'), matching: find.text('2 types')),
        findsOneWidget,
      );
    });

    testWidgets('on a phone the two dropdowns share one row', (t) async {
      t.view.physicalSize = const Size(402, 874);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final h = Harness();
      begin(h.inspector, 'A');
      await openList(t, h);
      final type = t.getRect(filter('type'));
      final status = t.getRect(filter('status'));
      expect(type.top, status.top);
      expect(status.right <= 402 - 16, isTrue, reason: '$status');
    });

    testWidgets('clear empties the store and shows the empty state', (t) async {
      final h = Harness();
      begin(h.inspector, 'A');
      await openList(t, h);
      await t.tap(find.byTooltip('Clear'));
      await t.pump();
      expect(h.inspector.store.calls, isEmpty);
      expect(find.text('No requests yet'), findsOneWidget);
    });

    testWidgets('flag off while open shows the disabled state', (t) async {
      final h = Harness();
      begin(h.inspector, 'A');
      await openList(t, h);
      h.flag.value = false;
      await t.pump();
      expect(find.text('Recording is off'), findsOneWidget);
      expect(find.text('A'), findsNothing);
      expect(t.takeException(), isNull);
    });
  });

  group('detail page', () {
    Future<void> openDetail(WidgetTester t, Harness h, String name) async {
      await openList(t, h);
      await t.tap(find.text(name));
      await t.pumpAndSettle();
    }

    testWidgets('row tap opens tabs with the right content', (t) async {
      final h = Harness(endpoint: 'https://api.test/graphql');
      final c = begin(
        h.inspector,
        'GetUser',
        variables: {'id': 7},
        headers: {'X-Test': 'yes'},
      );
      c
        ..status = InspectedStatus.ok
        ..httpStatus = 200
        ..duration = const Duration(milliseconds: 42)
        ..responseData = {
          'user': {'name': 'Ada'},
        };
      h.inspector.store.update(c);
      await openDetail(t, h, 'GetUser');
      expect(find.byType(InspectorCallView), findsOneWidget);
      expect(inView(find.text('42 ms')), findsOneWidget);
      expect(inView(find.text('OK')), findsOneWidget);
      expect(inView(find.textContaining('HTTP 200')), findsOneWidget);

      // Request is the first tab.
      expect(find.text('https://api.test/graphql'), findsOneWidget);
      expect(find.textContaining('query GetUser'), findsOneWidget);
      expect(find.textContaining('"id": 7'), findsOneWidget);
      expect(find.text('X-Test'), findsOneWidget);
      expect(find.text('yes'), findsOneWidget);

      await t.tap(find.text('Response'));
      await t.pumpAndSettle();
      expect(find.textContaining('"name": "Ada"'), findsOneWidget);
    });

    testWidgets('subscription shows the event log', (t) async {
      final h = Harness();
      final c = begin(h.inspector, 'OnMsg', type: OperationType.subscription);
      h.inspector.store
        ..addEvent(c, InspectedEvent(at: DateTime(2026), data: {'n': 1}))
        ..addEvent(c, InspectedEvent(at: DateTime(2026), data: {'n': 2}));
      await openDetail(t, h, 'OnMsg');
      await t.tap(find.text('Events'));
      await t.pumpAndSettle();
      expect(find.text('Events (2)'), findsOneWidget);
      expect(find.textContaining('"n": 1'), findsOneWidget);
      expect(
        t.getTopLeft(find.textContaining('"n": 1')).dy <
            t.getTopLeft(find.textContaining('"n": 2')).dy,
        isTrue,
      );
    });

    testWidgets('pending call updates live', (t) async {
      final h = Harness();
      final c = begin(h.inspector, 'Slow');
      await openDetail(t, h, 'Slow');
      expect(inView(find.text('Pending')), findsOneWidget);
      c
        ..status = InspectedStatus.ok
        ..duration = const Duration(milliseconds: 9);
      h.inspector.store.update(c);
      await t.pump();
      expect(inView(find.text('OK')), findsOneWidget);
      expect(inView(find.text('9 ms')), findsOneWidget);
    });

    testWidgets('survives clear and keeps last known data', (t) async {
      final h = Harness();
      begin(h.inspector, 'Gone');
      await openDetail(t, h, 'Gone');
      h.inspector.store.clear();
      await t.pump();
      expect(t.takeException(), isNull);
      expect(inView(find.text('Pending')), findsOneWidget);
    });

    testWidgets('empty fields say what is missing', (t) async {
      final h = Harness();
      begin(h.inspector, 'Bare');
      await openDetail(t, h, 'Bare');
      expect(find.text('No variables'), findsOneWidget);
      expect(find.text('No headers'), findsOneWidget);
      await t.tap(find.text('Response'));
      await t.pumpAndSettle();
      expect(find.text('Waiting for a response'), findsOneWidget);
      expect(find.text('No errors'), findsOneWidget);
    });

    testWidgets('huge payload is truncated with a footer', (t) async {
      final h = Harness();
      final c = begin(h.inspector, 'Huge');
      c
        ..status = InspectedStatus.ok
        ..responseData = {'blob': 'x' * 200000};
      h.inspector.store.update(c);
      await openDetail(t, h, 'Huge');
      await t.tap(find.text('Response'));
      await t.pumpAndSettle();
      expect(find.textContaining('more characters not shown'), findsOneWidget);
      expect(
        find.textContaining('Copy JSON for the full payload'),
        findsOneWidget,
      );
    });

    testWidgets('Copy cURL and Copy JSON write to the clipboard', (t) async {
      String? clip;
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            clip = (call.arguments as Map)['text'] as String;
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
      final h = Harness(endpoint: 'https://api.test/graphql');
      final c = begin(h.inspector, 'Copy');
      await openDetail(t, h, 'Copy');

      await t.tap(find.byTooltip('Copy cURL'));
      await t.pump();
      await t.pump();
      expect(clip, toCurl(c, endpoint: 'https://api.test/graphql'));
      expect(find.text('Copied cURL'), findsOneWidget);

      await t.tap(find.byTooltip('Copy JSON'));
      await t.pump();
      await t.pump();
      expect(clip, toJson(c));
      expect(jsonDecode(clip!)['operationName'], 'Copy');
      expect(find.text('Copied JSON'), findsOneWidget);
    });

    testWidgets('Copy cURL uses the placeholder without an endpoint', (
      t,
    ) async {
      String? clip;
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            clip = (call.arguments as Map)['text'] as String;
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
      final h = Harness();
      begin(h.inspector, 'P');
      await openDetail(t, h, 'P');
      await t.tap(find.byTooltip('Copy cURL'));
      await t.pump();
      expect(clip, contains('https://<your-endpoint>/graphql'));
    });
  });

  group('screens', () {
    InspectedCall at(
      MkGraphQLInspector i,
      String name,
      String screen,
      int visit,
      int ms, {
      InspectedStatus status = InspectedStatus.ok,
    }) {
      final c = begin(
        i,
        name,
        status: status,
        screen: screen,
        visitId: visit,
        startedAt: DateTime(2026, 1, 2, 3, 4, 5).add(Duration(seconds: visit)),
      );
      c.duration = Duration(milliseconds: ms);
      i.store.update(c);
      return c;
    }

    testWidgets('timeline groups calls under their screen visit', (t) async {
      final h = Harness();
      at(h.inspector, 'ListAnime', 'AnimeListRoute', 1, 120);
      at(h.inspector, 'GetAnime', 'AnimeDetailsRoute', 2, 80);
      at(
        h.inspector,
        'GetCharacters',
        'AnimeDetailsRoute',
        2,
        200,
        status: InspectedStatus.graphqlError,
      );
      await openList(t, h);
      expect(find.text('AnimeListRoute'), findsOneWidget);
      expect(find.text('AnimeDetailsRoute'), findsOneWidget);
      expect(find.textContaining('2 calls'), findsOneWidget);
      expect(find.textContaining('1 failed'), findsOneWidget);
      // Newest visit first, its calls oldest first.
      double y(String text) => t.getTopLeft(find.text(text)).dy;
      expect(y('AnimeDetailsRoute') < y('AnimeListRoute'), isTrue);
      expect(y('GetAnime') < y('GetCharacters'), isTrue);
      expect(y('GetCharacters') < y('AnimeListRoute'), isTrue);
    });

    Finder visit(int id) => find.byKey(ValueKey('inspector-visit-$id'));

    for (final wide in [false, true]) {
      testWidgets('${wide ? 'wide' : 'phone'}: a visit collapses and expands', (
        t,
      ) async {
        if (wide) {
          t.view.physicalSize = const Size(1200, 800);
          t.view.devicePixelRatio = 1;
          addTearDown(t.view.reset);
        }
        final h = Harness();
        at(h.inspector, 'ListAnime', 'AnimeListRoute', 1, 120);
        at(h.inspector, 'GetAnime', 'AnimeDetailsRoute', 2, 80);
        at(h.inspector, 'GetCast', 'AnimeDetailsRoute', 2, 200);
        await openList(t, h);
        expect(find.text('GetAnime'), findsOneWidget);

        await t.tap(visit(2));
        await t.pumpAndSettle();
        expect(find.text('GetAnime'), findsNothing);
        expect(find.text('GetCast'), findsNothing);
        // The collapsed header still summarises the visit.
        expect(find.text('AnimeDetailsRoute'), findsOneWidget);
        expect(find.textContaining('2 calls'), findsOneWidget);
        // Other visits are untouched.
        expect(find.text('ListAnime'), findsOneWidget);

        await t.tap(visit(2));
        await t.pumpAndSettle();
        expect(find.text('GetAnime'), findsOneWidget);
        expect(t.takeException(), isNull);
      });
    }

    testWidgets('a new call in a collapsed visit keeps it collapsed', (
      t,
    ) async {
      final h = Harness();
      at(h.inspector, 'GetAnime', 'AnimeDetailsRoute', 2, 80);
      await openList(t, h);
      await t.tap(visit(2));
      await t.pumpAndSettle();
      at(h.inspector, 'GetCast', 'AnimeDetailsRoute', 2, 40);
      await t.pumpAndSettle();
      expect(find.text('GetCast'), findsNothing);
      expect(find.textContaining('2 calls'), findsOneWidget);
    });

    testWidgets('visit headers announce their expanded state', (t) async {
      final handle = t.ensureSemantics();
      final h = Harness();
      at(h.inspector, 'GetAnime', 'AnimeDetailsRoute', 2, 80);
      await openList(t, h);
      expect(
        find.bySemanticsLabel(RegExp('^Collapse AnimeDetailsRoute')),
        findsOneWidget,
      );
      await t.tap(visit(2));
      await t.pumpAndSettle();
      expect(
        find.bySemanticsLabel(RegExp('^Expand AnimeDetailsRoute')),
        findsOneWidget,
      );
      handle.dispose();
    });

    testWidgets('search also matches the screen name', (t) async {
      final h = Harness();
      at(h.inspector, 'ListAnime', 'AnimeListRoute', 1, 120);
      at(h.inspector, 'GetAnime', 'AnimeDetailsRoute', 2, 80);
      await openList(t, h);
      await t.enterText(find.byKey(const Key('inspector-search')), 'details');
      await t.pump();
      expect(find.text('GetAnime'), findsOneWidget);
      expect(find.text('ListAnime'), findsNothing);
    });

    testWidgets('screens tab sums up per screen and filters the timeline', (
      t,
    ) async {
      final h = Harness();
      at(h.inspector, 'GetAnime', 'AnimeDetailsRoute', 1, 80);
      at(h.inspector, 'ListAnime', 'AnimeListRoute', 2, 120);
      at(
        h.inspector,
        'GetAnime',
        'AnimeDetailsRoute',
        3,
        340,
        status: InspectedStatus.transportError,
      );
      await openList(t, h);
      await t.tap(find.text('Screens'));
      await t.pumpAndSettle();
      final details = find.byKey(
        const ValueKey('inspector-screen-AnimeDetailsRoute'),
      );
      expect(details, findsOneWidget);
      expect(
        find.descendant(of: details, matching: find.textContaining('2 visits')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: details, matching: find.textContaining('1 failed')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: details, matching: find.text('340 ms')),
        findsOneWidget,
      );

      await t.tap(details);
      await t.pumpAndSettle();
      expect(find.text('ListAnime'), findsNothing);
      // Both visits of the screen are listed, the newest first.
      expect(find.textContaining('· 340 ms'), findsOneWidget);
      expect(find.textContaining('· 80 ms'), findsOneWidget);
      await t.tap(find.byTooltip('Show all screens'));
      await t.pump();
      expect(find.text('ListAnime'), findsOneWidget);
    });

    testWidgets('screens tab explains how to track screens', (t) async {
      final h = Harness();
      begin(h.inspector, 'Untracked');
      await openList(t, h);
      expect(find.text('Untracked'), findsOneWidget);
      await t.tap(find.text('Screens'));
      await t.pumpAndSettle();
      expect(find.text('No screens tracked'), findsOneWidget);
    });

    testWidgets('detail shows the call on its visit timeline', (t) async {
      final h = Harness();
      at(h.inspector, 'GetAnime', 'AnimeDetailsRoute', 1, 80);
      at(h.inspector, 'GetCharacters', 'AnimeDetailsRoute', 1, 200);
      await openList(t, h);
      await t.tap(find.text('GetCharacters'));
      await t.pumpAndSettle();
      expect(find.text('On AnimeDetailsRoute'), findsOneWidget);
      expect(find.text('2 calls this visit'), findsOneWidget);
      expect(find.text('200 ms'), findsWidgets);
    });
  });

  group('open()', () {
    Widget host(Harness h, {void Function(BuildContext)? onOpen}) =>
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => h.inspector.open(context),
              child: const Text('go'),
            ),
          ),
        );

    testWidgets('pushes the list page', (t) async {
      final h = Harness();
      await t.pumpWidget(host(h));
      await t.tap(find.text('go'));
      await t.pumpAndSettle();
      expect(find.byType(InspectorListPage), findsOneWidget);
    });

    testWidgets('no-op when disabled', (t) async {
      final h = Harness(enabled: false);
      await t.pumpWidget(host(h));
      await t.tap(find.text('go'));
      await t.pumpAndSettle();
      expect(find.byType(InspectorListPage), findsNothing);
      expect(t.takeException(), isNull);
    });

    testWidgets('no-op when disposed', (t) async {
      final h = Harness();
      await t.pumpWidget(host(h));
      h.inspector.dispose();
      await t.tap(find.text('go'));
      await t.pumpAndSettle();
      expect(find.byType(InspectorListPage), findsNothing);
      expect(t.takeException(), isNull);
    });
  });

  group('timing bar', () {
    Future<Rect> bar(
      WidgetTester t,
      double start,
      double width,
      double w,
    ) async {
      await t.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: w,
              child: TimingBar(
                start: start,
                width: width,
                color: const Color(0xFF000000),
              ),
            ),
          ),
        ),
      );
      expect(t.takeException(), isNull);
      final track = t.getRect(find.byType(TimingBar));
      final fill = t.getRect(
        find
            .descendant(
              of: find.byType(TimingBar),
              matching: find.byType(DecoratedBox),
            )
            .last,
      );
      return fill.shift(-track.topLeft);
    }

    testWidgets('a call at the very end of the axis does not throw', (t) async {
      final r = await bar(t, 1.0, 0.0, 300);
      expect(r.right, closeTo(300, 0.01));
      expect(r.width, closeTo(8, 0.01));
    });

    testWidgets('a tiny call is still a bar, not a dot', (t) async {
      final r = await bar(t, 0.5, 0.001, 300);
      expect(r.width, closeTo(8, 0.01));
      expect(r.left, closeTo(150, 0.01));
    });

    testWidgets('a track narrower than the minimum is filled', (t) async {
      final r = await bar(t, 0.9, 0.5, 4);
      expect(r.left, closeTo(0, 0.01));
      expect(r.width, closeTo(4, 0.01));
    });

    testWidgets('out of range values are clamped', (t) async {
      final r = await bar(t, -2, 5, 200);
      expect(r.left, 0);
      expect(r.width, closeTo(200, 0.01));
    });
  });

  group('layouts', () {
    testWidgets('phone: stats on top, a call opens in a sheet that closes', (
      t,
    ) async {
      final h = Harness();
      final c = begin(h.inspector, 'Fails', status: InspectedStatus.ok);
      c
        ..status = InspectedStatus.graphqlError
        ..duration = const Duration(milliseconds: 120);
      h.inspector.store.update(c);
      begin(h.inspector, 'Works', status: InspectedStatus.ok).duration =
          const Duration(milliseconds: 40);
      await openList(t, h);
      final stats = find.byKey(const Key('inspector-stats'));
      expect(
        find.descendant(of: stats, matching: find.text('2')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: stats, matching: find.text('1')),
        findsOneWidget,
        reason: 'one failed',
      );
      await t.tap(find.text('Fails'));
      await t.pumpAndSettle();
      expect(find.byType(InspectorCallView), findsOneWidget);
      await t.tap(find.byTooltip('Close'));
      await t.pumpAndSettle();
      expect(find.byType(InspectorCallView), findsNothing);
      expect(find.byType(InspectorListPage), findsOneWidget);
    });

    testWidgets('wide: the selected call shows beside the list', (t) async {
      t.view.physicalSize = const Size(1200, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final h = Harness();
      begin(h.inspector, 'First', status: InspectedStatus.ok);
      begin(h.inspector, 'Second', status: InspectedStatus.ok);
      await openList(t, h);
      expect(find.text('Select a request'), findsOneWidget);
      await t.tap(find.text('First'));
      await t.pumpAndSettle();
      expect(find.byType(InspectorCallView), findsOneWidget);
      expect(inView(find.text('First')), findsOneWidget);
      // Still on the list page, no route was pushed.
      expect(find.text('Second'), findsOneWidget);
      await t.tap(find.text('Second').first);
      await t.pumpAndSettle();
      expect(inView(find.text('Second')), findsOneWidget);
      await t.tap(find.byTooltip('Clear'));
      await t.pump();
      expect(find.text('Select a request'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  });

  testWidgets('uses no icon font, so it renders in hosts without one', (
    t,
  ) async {
    final h = Harness();
    final c = begin(h.inspector, 'Iconless', screen: 'Home', visitId: 1);
    await t.pumpWidget(h.app());
    expect(find.byType(Icon), findsNothing);
    await t.tap(overlayButton);
    await t.pumpAndSettle();
    expect(find.byType(Icon), findsNothing);
    await t.tap(find.text('Screens'));
    await t.pumpAndSettle();
    expect(find.byType(Icon), findsNothing);
    h.inspector.store.update(c);
    await t.tap(find.text('Timeline'));
    await t.pumpAndSettle();
    await t.tap(find.text('Iconless'));
    await t.pumpAndSettle();
    expect(find.byType(Icon), findsNothing);
    expect(find.byTooltip('Close'), findsOneWidget);
  });

  testWidgets('layout at 320x568 has no overflow', (t) async {
    t.view.physicalSize = const Size(320, 568);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final h = Harness(endpoint: 'https://api.test/graphql?token=${'a' * 80}');
    final c = begin(
      h.inspector,
      'AVeryLongOperationNameThatKeepsGoingAndGoingAndGoing',
      type: OperationType.subscription,
      variables: {'k': 'v' * 200},
      headers: {'Authorization': 'b' * 200},
    );
    c
      ..status = InspectedStatus.transportError
      ..httpStatus = 500
      ..duration = const Duration(milliseconds: 1234)
      ..transportError = 'connection reset ' * 10;
    h.inspector.store
      ..update(c)
      ..addEvent(c, InspectedEvent(at: DateTime(2026), data: {'a': 'z' * 300}));
    await t.pumpWidget(h.app());
    await t.tap(overlayButton);
    await t.pumpAndSettle();
    await t.tap(
      find.text('AVeryLongOperationNameThatKeepsGoingAndGoingAndGoing'),
    );
    await t.pumpAndSettle();
    for (final tab in ['Request', 'Response', 'Events']) {
      await t.tap(find.text(tab));
      await t.pumpAndSettle();
    }
    expect(t.takeException(), isNull);
  });
}
