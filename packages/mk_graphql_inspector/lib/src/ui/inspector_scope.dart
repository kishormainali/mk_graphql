// Hosts that still use the SDK's Material keep their theme there, so it is
// read (never built on) to follow the app's brightness and colour.
// ignore: deprecated_member_use
import 'package:flutter/material.dart' as sdk show Theme;
import 'package:material_ui/material_ui.dart';

import 'inspector_theme.dart';

/// Makes the inspector UI self-contained under any host.
///
/// Applies the inspector's graphite theme, light or dark and with an accent
/// chosen by [themeMode]: by default it follows the host app's theme
/// (`material_ui` or the SDK's Material), then the platform. Adds only the
/// rest that the host does not already provide: [Directionality],
/// [MediaQuery], an [Overlay] (for tooltips) and `material_ui`'s
/// `MaterialLocalizations`, so the UI works under SDK Material,
/// `material_ui`, Cupertino or a bare `WidgetsApp`.
class InspectorScope extends StatelessWidget {
  /// Creates the scope around [child].
  const InspectorScope({
    super.key,
    required this.child,
    this.themeMode = InspectorThemeMode.app,
  });

  /// The inspector UI.
  final Widget child;

  /// How light or dark and the accent are chosen.
  final InspectorThemeMode themeMode;

  /// The host app's brightness and primary colour, from a `material_ui` or
  /// SDK Material theme above [context], or `null` when there is none.
  static ({Brightness brightness, Color primary})? hostTheme(
    BuildContext context,
  ) {
    if (context.findAncestorWidgetOfExactType<Theme>() != null) {
      final t = Theme.of(context);
      return (brightness: t.brightness, primary: t.colorScheme.primary);
    }
    if (context.findAncestorWidgetOfExactType<sdk.Theme>() != null) {
      final t = sdk.Theme.of(context);
      return (brightness: t.brightness, primary: t.colorScheme.primary);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    var result = child;
    if (Overlay.maybeOf(context) == null) result = _OwnOverlay(child: result);
    final platform =
        MediaQuery.maybeOf(context)?.platformBrightness ?? Brightness.light;
    final host = themeMode == InspectorThemeMode.app
        ? hostTheme(context)
        : null;
    final brightness = switch (themeMode) {
      InspectorThemeMode.light => Brightness.light,
      InspectorThemeMode.dark => Brightness.dark,
      InspectorThemeMode.system => platform,
      InspectorThemeMode.app => host?.brightness ?? platform,
    };
    result = Theme(
      data: inspectorTheme(brightness, accent: host?.primary),
      child: result,
    );
    if (Localizations.of<MaterialLocalizations>(
          context,
          MaterialLocalizations,
        ) ==
        null) {
      result = Localizations(
        // DefaultMaterialLocalizations only supports English.
        locale: const Locale('en'),
        delegates: const <LocalizationsDelegate<dynamic>>[
          DefaultMaterialLocalizations.delegate,
          DefaultWidgetsLocalizations.delegate,
        ],
        child: result,
      );
    }
    if (MediaQuery.maybeOf(context) == null) {
      result = MediaQuery.fromView(view: View.of(context), child: result);
    }
    if (Directionality.maybeOf(context) == null) {
      result = Directionality(textDirection: TextDirection.ltr, child: result);
    }
    return result;
  }
}

/// An [Overlay] showing [child], for hosts that have none (tooltips need one).
class _OwnOverlay extends StatefulWidget {
  const _OwnOverlay({required this.child});

  final Widget child;

  @override
  State<_OwnOverlay> createState() => _OwnOverlayState();
}

class _OwnOverlayState extends State<_OwnOverlay> {
  late final OverlayEntry _entry = OverlayEntry(builder: (_) => widget.child);

  @override
  void didUpdateWidget(_OwnOverlay old) {
    super.didUpdateWidget(old);
    _entry.markNeedsBuild();
  }

  @override
  void dispose() {
    _entry
      ..remove()
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Overlay(initialEntries: [_entry]);
}
