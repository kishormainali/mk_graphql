// The Flutter SDK still ships Material; the replacement package is not an SDK
// dependency, so the deprecation is acknowledged here.
// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import 'inspector_theme.dart';

/// Makes the inspector UI self-contained under any host.
///
/// Always applies the inspector's own graphite theme, light or dark by
/// platform brightness. Adds only the rest that the host does not already
/// provide: [Directionality], [MediaQuery], an [Overlay] (for tooltips) and
/// SDK `MaterialLocalizations`, so the UI works under SDK Material,
/// `material_ui`, Cupertino or a bare `WidgetsApp`.
class InspectorScope extends StatelessWidget {
  /// Creates the scope around [child].
  const InspectorScope({super.key, required this.child});

  /// The inspector UI.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    var result = child;
    if (Overlay.maybeOf(context) == null) result = _OwnOverlay(child: result);
    // The inspector always uses its own graphite look, light or dark with
    // the platform, so a call reads the same in every host app.
    final brightness =
        MediaQuery.maybeOf(context)?.platformBrightness ?? Brightness.light;
    result = Theme(data: inspectorTheme(brightness), child: result);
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
