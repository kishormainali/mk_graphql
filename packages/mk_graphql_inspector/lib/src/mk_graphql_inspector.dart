import 'package:flutter/foundation.dart';
import 'package:gql_link/gql_link.dart';

import 'link/inspector_link.dart';
import 'redaction/inspector_redaction.dart';
import 'store/inspector_store.dart';

/// Feature-flag driven entry point of the traffic inspector.
///
/// ```dart
/// final inspector = MkGraphQLInspector(enabled: flagNotifier);
/// GraphQLClient(url: ..., interceptors: [inspector.link]);
/// ```
///
/// The [link] is created once and can stay installed permanently: recording
/// follows the current value of the [enabled] flag on every request, so
/// toggling needs no re-wiring. Without a flag the inspector is always
/// disabled.
class MkGraphQLInspector {
  /// Creates an inspector recording while [enabled] is true.
  ///
  /// When the flag flips to false and [clearOnDisable] is true the recorded
  /// calls are discarded. [maxEntries] must be greater than zero.
  MkGraphQLInspector({
    ValueListenable<bool>? enabled,
    InspectorRedaction redaction = const InspectorRedaction(),
    int maxEntries = 500,
    bool clearOnDisable = true,
  }) : _flag = enabled,
       _clearOnDisable = clearOnDisable,
       store = InspectorStore(maxEntries: maxEntries) {
    link = InspectorLink(
      store: store,
      isEnabled: () => isEnabled,
      redaction: redaction,
    );
    _wasEnabled = isEnabled;
    _flag?.addListener(_onFlagChanged);
  }

  final ValueListenable<bool>? _flag;
  final bool _clearOnDisable;
  bool _disposed = false;
  bool _wasEnabled = false;

  /// Where captured calls are kept.
  final InspectorStore store;

  /// The link to add to `GraphQLClient.interceptors`.
  late final Link link;

  /// Whether traffic is currently being recorded.
  bool get isEnabled {
    if (_disposed) return false;
    try {
      return _flag?.value ?? false;
    } catch (_) {
      return false;
    }
  }

  /// The flag for UI to listen to; constant false when no flag was given.
  /// Owned by the caller of the constructor, never disposed here.
  ValueListenable<bool> get enabledListenable =>
      _flag ?? const _ConstantFalse();

  void _onFlagChanged() {
    try {
      final now = isEnabled;
      if (_wasEnabled && !now && _clearOnDisable) store.clear();
      _wasEnabled = now;
    } catch (_) {
      // A misbehaving flag must never break the app.
    }
  }

  /// Stops listening to the flag and releases the store. The link keeps
  /// forwarding traffic untouched. Safe to call more than once.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    try {
      _flag?.removeListener(_onFlagChanged);
    } catch (_) {}
    store.dispose();
  }
}

class _ConstantFalse implements ValueListenable<bool> {
  const _ConstantFalse();

  @override
  bool get value => false;

  @override
  void addListener(VoidCallback listener) {}

  @override
  void removeListener(VoidCallback listener) {}
}
