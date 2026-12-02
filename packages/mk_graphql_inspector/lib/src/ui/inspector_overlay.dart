// The Flutter SDK still ships Material; the replacement package is not an SDK
// dependency, so the deprecation is acknowledged here.
// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';

import '../mk_graphql_inspector.dart';
import 'inspector_list_page.dart';
import 'inspector_scope.dart';

/// Wraps [child] with a small draggable floating button that opens the
/// inspector. Rendered only while `inspector.isEnabled`.
///
/// The UI is self-contained and works under SDK Material, `material_ui`,
/// Cupertino and bare `WidgetsApp` hosts; the theme follows the host only for
/// SDK Material hosts.
///
/// Intended for `MaterialApp.builder`, which sits above the Navigator, so pass
/// the app's [navigatorKey]:
///
/// ```dart
/// MaterialApp(
///   navigatorKey: navKey,
///   builder: (context, child) => InspectorOverlay(
///     inspector: inspector,
///     navigatorKey: navKey,
///     child: child!,
///   ),
/// );
/// ```
class InspectorOverlay extends StatefulWidget {
  /// Creates the overlay.
  const InspectorOverlay({
    super.key,
    required this.inspector,
    required this.child,
    this.navigatorKey,
    this.initialAlignment = const Alignment(0.9, 0.6),
  });

  /// The inspector to open.
  final MkGraphQLInspector inspector;

  /// The app content.
  final Widget child;

  /// Key of the app's navigator. Without it the nearest enclosing navigator is
  /// used, and nothing happens when there is none.
  final GlobalKey<NavigatorState>? navigatorKey;

  /// Where the button starts, relative to the screen.
  final Alignment initialAlignment;

  @override
  State<InspectorOverlay> createState() => _InspectorOverlayState();
}

class _InspectorOverlayState extends State<InspectorOverlay> {
  static const double _size = 52;
  static const double _edge = 8;

  // Position as fractions (0..1) of the free space, so it survives rotation.
  late double _fx = ((widget.initialAlignment.x + 1) / 2).clamp(0.0, 1.0);
  late double _fy = ((widget.initialAlignment.y + 1) / 2).clamp(0.0, 1.0);

  void _open() {
    final nav = widget.navigatorKey?.currentState ?? Navigator.maybeOf(context);
    if (nav == null || !widget.inspector.isEnabled) return;
    nav.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => InspectorListPage(inspector: widget.inspector),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final inspector = widget.inspector;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        widget.child,
        ListenableBuilder(
          listenable: inspector.enabledListenable,
          builder: (context, _) {
            if (!inspector.isEnabled) return const SizedBox.shrink();
            return Positioned.fill(
              child: LayoutBuilder(
                builder: (context, box) {
                  // Keep the button and its badge clear of system bars and
                  // the screen edge.
                  final pad = MediaQuery.paddingOf(context);
                  final left = pad.left + _edge;
                  final top = pad.top + _edge;
                  final freeW =
                      (box.maxWidth - _size - left - pad.right - _edge).clamp(
                        0.0,
                        1e9,
                      );
                  final freeH =
                      (box.maxHeight - _size - top - pad.bottom - _edge).clamp(
                        0.0,
                        1e9,
                      );
                  return Stack(
                    children: [
                      Positioned(
                        left: left + _fx.clamp(0.0, 1.0) * freeW,
                        top: top + _fy.clamp(0.0, 1.0) * freeH,
                        width: _size,
                        height: _size,
                        child: GestureDetector(
                          onPanUpdate: (d) => setState(() {
                            if (freeW > 0) {
                              _fx = (_fx + d.delta.dx / freeW).clamp(0.0, 1.0);
                            }
                            if (freeH > 0) {
                              _fy = (_fy + d.delta.dy / freeH).clamp(0.0, 1.0);
                            }
                          }),
                          child: _Button(inspector: inspector, onTap: _open),
                        ),
                      ),
                    ],
                  );
                },
              ),
            );
          },
        ),
      ],
    );
  }
}

class _Button extends StatelessWidget {
  const _Button({required this.inspector, required this.onTap});

  final MkGraphQLInspector inspector;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InspectorScope(child: Builder(builder: _buildButton));
  }

  Widget _buildButton(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: inspector.store,
      builder: (context, _) {
        final n = inspector.store.calls.length;
        return Semantics(
          button: true,
          container: true,
          excludeSemantics: true,
          label: 'Open inspector, $n requests',
          onTap: onTap,
          child: Badge(
            isLabelVisible: n > 0,
            label: Text(n > 99 ? '99+' : '$n'),
            child: Material(
              key: const Key('inspector-overlay-button'),
              color: scheme.primaryContainer,
              elevation: 4,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: onTap,
                child: Center(
                  child: Icon(
                    Icons.bug_report_outlined,
                    color: scheme.onPrimaryContainer,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
