import 'package:flutter/widgets.dart';

/// One visit of a screen: opening the same screen twice gives two visits.
@immutable
class InspectorScreenVisit {
  /// Creates a visit record.
  const InspectorScreenVisit({
    required this.id,
    required this.name,
    required this.startedAt,
  });

  /// Increasing id, unique per tracker.
  final int id;

  /// Screen name, usually the route name.
  final String name;

  /// When the screen became the current one.
  final DateTime startedAt;
}

/// Route name prefix of the inspector's own pages, which are never tracked.
const String kInspectorRoutePrefix = 'mk_graphql_inspector/';

/// Keeps the screen that is showing right now, so each recorded call can be
/// attributed to the screen that made it.
///
/// Updated by the observers from [createObserver] and by [setScreen].
class InspectorScreenTracker {
  int _nextVisitId = 0;
  InspectorScreenVisit? _current;

  /// The screen showing right now, or `null` before the first one.
  InspectorScreenVisit? get current => _current;

  /// Makes [name] the current screen and starts a new visit of it, unless it
  /// is already the current screen. Empty names are ignored.
  void setScreen(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed == _current?.name) return;
    _current = InspectorScreenVisit(
      id: ++_nextVisitId,
      name: trimmed,
      startedAt: DateTime.now(),
    );
  }

  /// A new [NavigatorObserver] that reports the top page route of the
  /// navigator it is attached to. A navigator observer can belong to one
  /// navigator only, so every navigator needs its own instance.
  NavigatorObserver createObserver() => _InspectorNavigatorObserver(this);
}

/// Name of [route] for display, or `null` when it is not a screen.
String? screenNameOf(Route<dynamic>? route) {
  if (route is! PageRoute) return null;
  final name = route.settings.name;
  if (name != null && name.startsWith(kInspectorRoutePrefix)) return null;
  if (name != null && name.isNotEmpty && name != '/') return name;
  return name == '/' ? 'Home' : route.runtimeType.toString();
}

class _InspectorNavigatorObserver extends NavigatorObserver {
  _InspectorNavigatorObserver(this._tracker);

  final InspectorScreenTracker _tracker;

  void _show(Route<dynamic>? route) {
    final name = screenNameOf(route);
    if (name != null) _tracker.setScreen(name);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _show(route);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _show(previousRoute);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute?.isCurrent ?? false) _show(previousRoute);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (newRoute?.isCurrent ?? false) _show(newRoute);
  }
}
