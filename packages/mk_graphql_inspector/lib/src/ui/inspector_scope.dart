// The Flutter SDK still ships Material; the replacement package is not an SDK
// dependency, so the deprecation is acknowledged here.
// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

/// Makes the inspector UI self-contained under any host.
///
/// Adds only what the host does not already provide: [Directionality],
/// [MediaQuery], an [Overlay] (for tooltips), SDK `MaterialLocalizations` and an SDK [Theme]. Under an SDK
/// `MaterialApp` nothing is overridden, so the host theme is followed. Under
/// any other host (`material_ui`, Cupertino, a bare `WidgetsApp`) a Material 3
/// theme seeded with indigo is used, light or dark by platform brightness.
class InspectorScope extends StatelessWidget {
  /// Creates the scope around [child].
  const InspectorScope({super.key, required this.child});

  /// The inspector UI.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    var result = child;
    if (Overlay.maybeOf(context) == null) result = _OwnOverlay(child: result);
    if (context.findAncestorWidgetOfExactType<Theme>() == null) {
      final brightness =
          MediaQuery.maybeOf(context)?.platformBrightness ?? Brightness.light;
      result = Theme(
        data: ThemeData(
          colorScheme: ColorScheme.fromSeed(
            seedColor: Colors.indigo,
            brightness: brightness,
          ),
          useMaterial3: true,
        ),
        child: result,
      );
    }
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
