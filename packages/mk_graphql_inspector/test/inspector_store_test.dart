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
}
