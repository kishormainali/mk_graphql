import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:gql_link/gql_link.dart';

import 'link/inspector_link.dart';
import 'redaction/inspector_redaction.dart';
import 'screen/screen_tracker.dart';
import 'store/inspector_store.dart';
import 'ui/inspector_list_page.dart';
import 'ui/inspector_theme.dart';

/// Feature-flag driven entry point of the traffic inspector.
///
/// Typical per-user wiring: feed a [ValueNotifier] from your remote config
/// and hand it to the inspector.
///
/// ```dart
/// final flag = ValueNotifier<bool>(false);
/// final sub = remoteConfig.onChange.listen(
///   (c) => flag.value = c.boolFor('inspector') && user.isInternal,
/// );
///
/// final inspector = MkGraphQLInspector(enabled: flag);
/// final client = GraphQLClient(url: ..., interceptors: [inspector.link]);
///
/// // On teardown. The inspector never disposes the flag you gave it.
/// await sub.cancel();
/// inspector.dispose();
/// flag.dispose();
/// ```
///
/// The [link] is created once and can stay installed permanently: recording
/// follows the current value of the flag on every request, so toggling needs
/// no re-wiring. Without a flag the inspector is always disabled. When the
/// flag turns off, recorded calls are discarded unless `clearOnDisable` is
/// false.
class MkGraphQLInspector {
  /// Creates an inspector recording while [enabled] is true.
  ///
  /// When the flag flips to false and [clearOnDisable] is true the recorded
  /// calls are discarded. [maxEntries] must be greater than zero.
  MkGraphQLInspector({
    ValueListenable<bool>? enabled,
    this.redaction = const InspectorRedaction(),
    int maxEntries = 500,
    bool clearOnDisable = true,
    this.endpoint,
    this.themeMode = InspectorThemeMode.app,
  }) : _flag = enabled,
       _clearOnDisable = clearOnDisable,
       store = InspectorStore(maxEntries: maxEntries) {
    link = InspectorLink(
      store: store,
      isEnabled: () => isEnabled,
      redaction: this.redaction,
      currentScreen: () => screens.current,
    );
    _wasEnabled = isEnabled;
    _flag?.addListener(_onFlagChanged);
  }

  final ValueListenable<bool>? _flag;
  final bool _clearOnDisable;
  bool _disposed = false;
  bool _wasEnabled = false;

  /// The GraphQL endpoint URL, used only by the "Copy cURL" action of the
  /// inspector UI. When null a placeholder URL is used.
  final String? endpoint;

  /// The redaction rules applied to recorded traffic.
  final InspectorRedaction redaction;

  /// How the inspector UI picks light or dark and its accent. By default it
  /// follows the host app's theme.
  final InspectorThemeMode themeMode;

  /// Where captured calls are kept.
  final InspectorStore store;

  /// How many inspector pages are on screen; the overlay hides its handle
  /// while one is open, so it never covers the inspector itself.
  @internal
  final ValueNotifier<int> pagesOpen = ValueNotifier<int>(0);

  /// Tracks which screen is showing, so calls are grouped by the screen
  /// that made them.
  final InspectorScreenTracker screens = InspectorScreenTracker();

  /// A new observer that reports the top page route of a navigator, so the
  /// inspector can group calls by screen. Add one to every navigator whose
  /// screens you want tracked, for example
  /// `MaterialApp(navigatorObservers: [inspector.navigatorObserver()])` or,
  /// with auto_route,
  /// `router.config(navigatorObservers: () => [inspector.navigatorObserver()])`.
  ///
  /// Screens are named after `RouteSettings.name`, falling back to the
  /// route's type. Dialogs and other non-page routes keep the screen below
  /// them, and the inspector's own pages are ignored.
  NavigatorObserver navigatorObserver() => screens.createObserver();

  /// Sets the current screen by hand, for navigation that does not go
  /// through a [Navigator] (tabs, page views, custom routers).
  void setScreen(String name) => screens.setScreen(name);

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
  /// Owned by the caller of the constructor, never disposed here. It is the
  /// caller's flag itself, so after [dispose] it still reports the flag's
  /// value while [isEnabled] is false.
  ValueListenable<bool> get enabledListenable =>
      _flag ?? const _ConstantFalse();

  void _onFlagChanged() {
    if (_disposed) return;
    try {
      final now = isEnabled;
      if (_wasEnabled && !now && _clearOnDisable) store.clear();
      _wasEnabled = now;
    } catch (_) {
      // A misbehaving flag must never break the app.
    }
  }

  /// Pushes the inspector's list page on the navigator of [context].
  ///
  /// Does nothing while the inspector is disabled or after [dispose].
  void open(BuildContext context, {bool rootNavigator = true}) {
    if (!isEnabled) return;
    Navigator.of(context, rootNavigator: rootNavigator).push<void>(
      MaterialPageRoute<void>(
        settings: const RouteSettings(name: '${kInspectorRoutePrefix}list'),
        builder: (_) => InspectorListPage(inspector: this),
      ),
    );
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
    pagesOpen.dispose();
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
