// ignore_for_file: deprecated_member_use
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gql/ast.dart' show OperationType;
import 'package:mk_graphql_inspector/mk_graphql_inspector.dart';

InspectedCall begin(
  MkGraphQLInspector i,
  String name, {
  OperationType type = OperationType.query,
  InspectedStatus status = InspectedStatus.pending,
  Map<String, Object?> variables = const {},
  Map<String, String> headers = const {},
}) => i.store.begin(
  (id) => InspectedCall(
    id: id,
    operationName: name,
    operationType: type,
    document: '${type.name} $name { field }',
    variables: variables,
    requestHeaders: headers,
    startedAt: DateTime(2026, 1, 2, 3, 4, 5),
    status: status,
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
      expect(find.text('0'), findsNothing);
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

      await t.tap(find.widgetWithText(FilterChip, 'mutation'));
      await t.pump();
      expect(find.text('Q1'), findsNothing);
      expect(find.text('M1'), findsOneWidget);
      expect(find.text('M2'), findsOneWidget);

      await t.tap(find.widgetWithText(FilterChip, 'error'));
      await t.pump();
      expect(find.text('M1'), findsOneWidget);
      expect(find.text('M2'), findsOneWidget);

      await t.tap(find.widgetWithText(FilterChip, 'mutation'));
      await t.tap(find.widgetWithText(FilterChip, 'error'));
      await t.tap(find.widgetWithText(FilterChip, 'pending'));
      await t.pump();
      expect(find.text('S1'), findsOneWidget);
      expect(find.text('Q1'), findsNothing);

      await t.tap(find.widgetWithText(FilterChip, 'pending'));
      await t.tap(find.widgetWithText(FilterChip, 'ok'));
      await t.pump();
      expect(find.text('Q1'), findsOneWidget);
      expect(find.text('M1'), findsNothing);
    });

    testWidgets('clear empties the store and shows the empty state', (t) async {
      final h = Harness();
      begin(h.inspector, 'A');
      await openList(t, h);
      await t.tap(find.byTooltip('Clear'));
      await t.pump();
      expect(h.inspector.store.calls, isEmpty);
      expect(find.text('No requests recorded'), findsOneWidget);
    });

    testWidgets('flag off while open shows the disabled state', (t) async {
      final h = Harness();
      begin(h.inspector, 'A');
      await openList(t, h);
      h.flag.value = false;
      await t.pump();
      expect(find.text('Inspector is disabled'), findsOneWidget);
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
      expect(find.byType(InspectorDetailPage), findsOneWidget);
      expect(find.text('Overview'), findsOneWidget);
      expect(find.text('https://api.test/graphql'), findsOneWidget);
      expect(find.text('42 ms'), findsOneWidget);
      expect(find.text('200'), findsOneWidget);

      await t.tap(find.text('Request'));
      await t.pumpAndSettle();
      expect(find.textContaining('query GetUser'), findsOneWidget);
      expect(find.textContaining('"id": 7'), findsOneWidget);
      expect(find.textContaining('X-Test: yes'), findsOneWidget);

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
      await t.tap(find.text('Response'));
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
      expect(find.text('Pending'), findsOneWidget);
      c
        ..status = InspectedStatus.ok
        ..duration = const Duration(milliseconds: 9);
      h.inspector.store.update(c);
      await t.pump();
      expect(find.text('OK'), findsOneWidget);
      expect(find.text('9 ms'), findsOneWidget);
    });

    testWidgets('survives clear and keeps last known data', (t) async {
      final h = Harness();
      begin(h.inspector, 'Gone');
      await openDetail(t, h, 'Gone');
      h.inspector.store.clear();
      await t.pump();
      expect(t.takeException(), isNull);
      expect(find.text('Pending'), findsOneWidget);
    });

    testWidgets('null fields show not available', (t) async {
      final h = Harness();
      begin(h.inspector, 'Bare');
      await openDetail(t, h, 'Bare');
      expect(find.text('not available'), findsWidgets);
      await t.tap(find.text('Response'));
      await t.pumpAndSettle();
      expect(find.text('not available'), findsOneWidget);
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
      expect(find.textContaining('…(truncated,'), findsOneWidget);
      expect(
        find.textContaining('use Copy JSON for the full payload'),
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
    await t.tap(find.byType(ListTile).first);
    await t.pumpAndSettle();
    for (final tab in ['Request', 'Response', 'Overview']) {
      await t.tap(find.text(tab));
      await t.pumpAndSettle();
    }
    expect(t.takeException(), isNull);
  });
}
