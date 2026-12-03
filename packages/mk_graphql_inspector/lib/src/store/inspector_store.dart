import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import '../model/inspected_call.dart';

/// Capped in-memory ring buffer of [InspectedCall]s that notifies listeners.
///
/// The store is the single owner of mutations visible to listeners. Calls that
/// were evicted or cleared are ignored by [update] and [addEvent], so a late
/// in-flight call can never reappear.
class InspectorStore extends ChangeNotifier {
  /// Creates a store keeping at most [maxEntries] calls and [maxEventsPerCall]
  /// events per call. Both must be greater than zero.
  InspectorStore({this.maxEntries = 500, this.maxEventsPerCall = 200}) {
    if (maxEntries <= 0) {
      throw ArgumentError.value(maxEntries, 'maxEntries', 'must be > 0');
    }
    if (maxEventsPerCall <= 0) {
      throw ArgumentError.value(
        maxEventsPerCall,
        'maxEventsPerCall',
        'must be > 0',
      );
    }
  }

  /// Maximum number of calls retained; the oldest is dropped beyond this.
  final int maxEntries;

  /// Maximum events retained per call; the oldest is dropped beyond this.
  final int maxEventsPerCall;

  final Queue<InspectedCall> _calls = Queue<InspectedCall>(); // oldest first
  final Map<int, InspectedCall> _live = <int, InspectedCall>{};
  int _nextId = 1;
  List<InspectedCall>? _snapshot;
  bool _disposed = false;
  bool _notifyPending = false;

  @override
  void dispose() {
    _disposed = true;
    _calls.clear();
    _live.clear();
    _snapshot = const <InspectedCall>[];
    super.dispose();
  }

  /// Notifies listeners unless disposed; defers to after the frame when called
  /// while the framework is building/laying out/painting, coalescing repeats.
  void _notify() {
    if (_disposed) return;
    SchedulerBinding? binding;
    try {
      binding = SchedulerBinding.instance;
    } catch (_) {
      binding = null;
    }
    if (binding == null) {
      notifyListeners();
      return;
    }
    switch (binding.schedulerPhase) {
      case SchedulerPhase.idle:
      case SchedulerPhase.transientCallbacks:
      case SchedulerPhase.midFrameMicrotasks:
      case SchedulerPhase.postFrameCallbacks:
        notifyListeners();
      case SchedulerPhase.persistentCallbacks:
        if (_notifyPending) return;
        _notifyPending = true;
        binding.addPostFrameCallback((_) {
          _notifyPending = false;
          if (!_disposed) notifyListeners();
        });
    }
  }

  /// Recorded calls, newest first. The returned list is unmodifiable and is
  /// reused until the set of calls changes.
  List<InspectedCall> get calls =>
      _snapshot ??= List<InspectedCall>.unmodifiable(_calls.toList().reversed);

  /// Creates and records a call using a freshly assigned id, evicting the
  /// oldest call if the cap is exceeded, and notifies listeners.
  ///
  /// [build] must return an object carrying the supplied id, and the caller
  /// must keep and mutate that exact instance for [update]/[addEvent]
  /// (membership is identity-based). After [dispose] the call is returned but
  /// not stored.
  InspectedCall begin(InspectedCall Function(int id) build) {
    final id = _nextId++;
    final call = build(id);
    assert(call.id == id, 'build must return a call with the supplied id');
    if (_disposed) return call;
    _calls.add(call);
    _live[call.id] = call;
    while (_calls.length > maxEntries) {
      _live.remove(_calls.removeFirst().id);
    }
    _snapshot = null;
    _notify();
    return call;
  }

  bool _isLive(InspectedCall call) => identical(_live[call.id], call);

  /// Notifies listeners that [call] changed. Ignored if [call] was evicted or
  /// cleared.
  void update(InspectedCall call) {
    if (!_isLive(call)) return;
    _notify();
  }

  /// Appends [e] to [call]'s events, dropping the oldest beyond
  /// [maxEventsPerCall], and notifies listeners. Ignored if [call] was evicted
  /// or cleared.
  void addEvent(InspectedCall call, InspectedEvent e) {
    if (!_isLive(call)) return;
    call.events.add(e);
    final excess = call.events.length - maxEventsPerCall;
    if (excess > 0) call.events.removeRange(0, excess);
    _notify();
  }

  /// Removes all calls and notifies listeners.
  void clear() {
    if (_disposed) return;
    _calls.clear();
    _live.clear();
    _snapshot = null;
    _notify();
  }
}
