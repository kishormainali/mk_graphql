import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gql/ast.dart';
import 'package:mk_graphql_inspector/mk_graphql_inspector.dart';

InspectedCall _call(int id, {String name = 'Op'}) => InspectedCall(
  id: id,
  operationName: name,
  operationType: OperationType.query,
  document: 'query $name { a }',
  variables: const {},
  requestHeaders: const {},
  startedAt: DateTime(2026),
);

InspectedEvent _event(int n) => InspectedEvent(at: DateTime(2026), data: n);

void main() {
  test('caps at maxEntries dropping oldest', () {
    final store = InspectorStore(maxEntries: 3);
    for (var i = 0; i < 5; i++) {
      store.begin((id) => _call(id));
    }
    expect(store.calls.map((c) => c.id), [5, 4, 3]);
  });

  test('calls are newest first', () {
    final store = InspectorStore();
    store.begin((id) => _call(id, name: 'a'));
    store.begin((id) => _call(id, name: 'b'));
    expect(store.calls.map((c) => c.operationName), ['b', 'a']);
  });

  test('ids increase', () {
    final store = InspectorStore();
    final a = store.begin((id) => _call(id));
    final b = store.begin((id) => _call(id));
    expect(b.id, greaterThan(a.id));
  });

  test('update on an evicted call does not re-add it', () {
    final store = InspectorStore(maxEntries: 1);
    final old = store.begin((id) => _call(id));
    store.begin((id) => _call(id));
    var notified = 0;
    store.addListener(() => notified++);
    old.status = InspectedStatus.ok;
    store.update(old);
    store.addEvent(old, _event(1));
    expect(store.calls, hasLength(1));
    expect(store.calls.single, isNot(same(old)));
    expect(old.events, isEmpty);
    expect(notified, 0);
  });

  test('update after clear is ignored', () {
    final store = InspectorStore();
    final c = store.begin((id) => _call(id));
    store.clear();
    var notified = 0;
    store.addListener(() => notified++);
    store.update(c);
    store.addEvent(c, _event(1));
    expect(store.calls, isEmpty);
    expect(notified, 0);
  });

  test('addEvent caps at maxEventsPerCall', () {
    final store = InspectorStore(maxEventsPerCall: 2);
    final c = store.begin((id) => _call(id));
    for (var i = 0; i < 5; i++) {
      store.addEvent(c, _event(i));
    }
    expect(c.events.map((e) => e.data), [3, 4]);
  });

  test('notifies listeners on begin/update/clear', () {
    final store = InspectorStore();
    var n = 0;
    store.addListener(() => n++);
    final c = store.begin((id) => _call(id));
    expect(n, 1);
    store.update(c);
    expect(n, 2);
    store.addEvent(c, _event(1));
    expect(n, 3);
    store.clear();
    expect(n, 4);
  });

  test('invalid caps throw ArgumentError', () {
    expect(() => InspectorStore(maxEntries: 0), throwsArgumentError);
    expect(() => InspectorStore(maxEventsPerCall: 0), throwsArgumentError);
    expect(() => InspectorStore(maxEntries: -1), throwsArgumentError);
  });

  test('calls is unmodifiable and reflects changes', () {
    final store = InspectorStore();
    store.begin((id) => _call(id));
    final first = store.calls;
    expect(() => first.add(_call(99)), throwsUnsupportedError);
    expect(identical(store.calls, first), isTrue);
    store.begin((id) => _call(id));
    expect(store.calls, hasLength(2));
  });

  test('late calls after dispose do not throw or notify', () {
    final store = InspectorStore();
    final c = store.begin((id) => _call(id));
    store.dispose();
    late InspectedCall late0;
    expect(() => late0 = store.begin((id) => _call(id)), returnsNormally);
    expect(late0.id, isNot(c.id));
    expect(() => store.update(c), returnsNormally);
    expect(() => store.addEvent(c, _event(1)), returnsNormally);
    expect(store.clear, returnsNormally);
    expect(store.calls, isEmpty);
  });

  test('old snapshot is unchanged after later begin/clear', () {
    final store = InspectorStore();
    store.begin((id) => _call(id));
    final snap = store.calls;
    store.begin((id) => _call(id));
    expect(snap, hasLength(1));
    store.clear();
    expect(snap, hasLength(1));
  });

  test('update with a different object sharing a live id is ignored', () {
    final store = InspectorStore();
    final live = store.begin((id) => _call(id));
    var n = 0;
    store.addListener(() => n++);
    final impostor = _call(live.id);
    store.update(impostor);
    store.addEvent(impostor, _event(1));
    expect(n, 0);
    expect(impostor.events, isEmpty);
  });

  test('begin that evicts notifies exactly once', () {
    final store = InspectorStore(maxEntries: 1);
    store.begin((id) => _call(id));
    var n = 0;
    store.addListener(() => n++);
    store.begin((id) => _call(id));
    expect(n, 1);
  });

  testWidgets('begin during build defers notification until after frame', (
    tester,
  ) async {
    final store = InspectorStore();
    var builds = 0;
    var started = false;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Column(
          children: [
            ListenableBuilder(
              listenable: store,
              builder: (_, _) {
                builds++;
                return Text('${store.calls.length}');
              },
            ),
            Builder(
              builder: (_) {
                if (!started) {
                  started = true;
                  final c = store.begin((id) => _call(id));
                  store.update(c);
                  store.update(c);
                }
                return const SizedBox();
              },
            ),
          ],
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    // One coalesced deferred notification triggers exactly one rebuild.
    await tester.pump();
    expect(builds, 2);
    expect(find.text('1'), findsOneWidget);
  });
}
