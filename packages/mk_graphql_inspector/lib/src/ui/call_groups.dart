import '../model/inspected_call.dart';
import 'ui_helpers.dart';

/// The calls of one screen visit, oldest first.
class VisitGroup {
  /// Creates a group.
  VisitGroup({
    required this.visitId,
    required this.screen,
    required this.calls,
  });

  /// The visit, or `null` for calls made while no screen was tracked.
  final int? visitId;

  /// Screen name, or `null` for untracked calls.
  final String? screen;

  /// Calls oldest first.
  final List<InspectedCall> calls;

  /// Start of the first call.
  DateTime get start => calls.first.startedAt;

  /// Latest end of any call, counting running calls up to [now].
  DateTime end(DateTime now) {
    var end = start;
    for (final c in calls) {
      final e = c.startedAt.add(elapsedOf(c, now));
      if (e.isAfter(end)) end = e;
    }
    return end;
  }

  /// Number of failed calls.
  int get failed => calls.where((c) => isFailure(c.status)).length;
}

/// Groups [newestFirst] by screen visit. Groups come newest first, calls in
/// each group oldest first, so a group reads as a timeline.
List<VisitGroup> groupByVisit(List<InspectedCall> newestFirst) {
  final byKey = <Object, VisitGroup>{};
  final order = <VisitGroup>[];
  for (final c in newestFirst) {
    final key = c.visitId ?? const _Untracked();
    final group = byKey.putIfAbsent(key, () {
      final g = VisitGroup(visitId: c.visitId, screen: c.screen, calls: []);
      order.add(g);
      return g;
    });
    group.calls.insert(0, c);
  }
  return order;
}

class _Untracked {
  const _Untracked();
}

/// Totals of one screen across all its visits.
class ScreenSummary {
  /// Creates a summary.
  ScreenSummary(this.name);

  /// Screen name.
  final String name;

  final Set<int> _visits = <int>{};

  /// Number of calls.
  int calls = 0;

  /// Number of failed calls.
  int failed = 0;

  /// Slowest finished call.
  Duration? slowest;

  /// When the screen last made a call.
  DateTime? lastCall;

  /// Number of visits with at least one call.
  int get visits => _visits.length;

  void _add(InspectedCall c) {
    calls++;
    if (isFailure(c.status)) failed++;
    if (c.visitId != null) _visits.add(c.visitId!);
    final d = c.duration;
    if (d != null && (slowest == null || d > slowest!)) slowest = d;
    if (lastCall == null || c.startedAt.isAfter(lastCall!)) {
      lastCall = c.startedAt;
    }
  }
}

/// One summary per tracked screen, the most recently active first.
List<ScreenSummary> summarizeScreens(Iterable<InspectedCall> calls) {
  final byName = <String, ScreenSummary>{};
  for (final c in calls) {
    final name = c.screen;
    if (name == null) continue;
    byName.putIfAbsent(name, () => ScreenSummary(name))._add(c);
  }
  return byName.values.toList()
    ..sort((a, b) => b.lastCall!.compareTo(a.lastCall!));
}
