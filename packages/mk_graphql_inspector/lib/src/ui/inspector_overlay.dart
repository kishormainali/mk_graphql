// The Flutter SDK still ships Material; the replacement package is not an SDK
// dependency, so the deprecation is acknowledged here.
// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';

import '../mk_graphql_inspector.dart';
import 'inspector_list_page.dart';
import '../model/inspected_call.dart';
import '../screen/screen_tracker.dart';
import 'inspector_scope.dart';
import 'inspector_theme.dart';
import 'ui_helpers.dart';

/// Wraps [child] with a small draggable handle that opens the inspector: a
/// status dot and the number of recorded calls. The dot turns red once a
/// call has failed and blue while one is running. Rendered only while
/// `inspector.isEnabled`.
///
/// The inspector always uses its own graphite look, light or dark with the
/// platform, and works under SDK Material, `material_ui`, Cupertino and bare
/// `WidgetsApp` hosts.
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
  static const double _width = 72;
  static const double _height = 40;
  static const double _edge = 8;

  // Position as fractions (0..1) of the free space, so it survives rotation.
  late double _fx = ((widget.initialAlignment.x + 1) / 2).clamp(0.0, 1.0);
  late double _fy = ((widget.initialAlignment.y + 1) / 2).clamp(0.0, 1.0);

  void _open() {
    final nav = widget.navigatorKey?.currentState ?? Navigator.maybeOf(context);
    if (nav == null || !widget.inspector.isEnabled) return;
    nav.push<void>(
      MaterialPageRoute<void>(
        settings: const RouteSettings(name: '${kInspectorRoutePrefix}list'),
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
          listenable: Listenable.merge([
            inspector.enabledListenable,
            inspector.pagesOpen,
          ]),
          builder: (context, _) {
            // Hidden while the flag is off, and while the inspector's own
            // pages are open so it never covers them.
            if (!inspector.isEnabled || inspector.pagesOpen.value > 0) {
              return const SizedBox.shrink();
            }
            return Positioned.fill(
              child: LayoutBuilder(
                builder: (context, box) {
                  // Keep the button and its badge clear of system bars and
                  // the screen edge.
                  final pad = MediaQuery.paddingOf(context);
                  final left = pad.left + _edge;
                  final top = pad.top + _edge;
                  final freeW =
                      (box.maxWidth - _width - left - pad.right - _edge).clamp(
                        0.0,
                        1e9,
                      );
                  final freeH =
                      (box.maxHeight - _height - top - pad.bottom - _edge)
                          .clamp(0.0, 1e9);
                  return Stack(
                    children: [
                      Positioned(
                        left: left + _fx.clamp(0.0, 1.0) * freeW,
                        top: top + _fy.clamp(0.0, 1.0) * freeH,
                        width: _width,
                        height: _height,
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
    final p = InspectorPalette.of(context);
    return ListenableBuilder(
      listenable: inspector.store,
      builder: (context, _) {
        final calls = inspector.store.calls;
        final n = calls.length;
        // One signal: red once anything failed, blue while a call is live.
        final failed = calls.any((c) => isFailure(c.status));
        final live = calls.any((c) => c.status == InspectedStatus.pending);
        final dot = failed
            ? p.negative
            : live
            ? p.accent
            : p.textMuted;
        return Semantics(
          button: true,
          container: true,
          excludeSemantics: true,
          label: 'Open inspector, $n requests',
          onTap: onTap,
          child: Material(
            key: const Key('inspector-overlay-button'),
            color: p.raised,
            shape: StadiumBorder(side: BorderSide(color: p.hairline)),
            elevation: 0,
            shadowColor: Colors.transparent,
            child: InkWell(
              customBorder: const StadiumBorder(),
              onTap: onTap,
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  shape: const StadiumBorder(),
                  shadows: [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: p.brightness == Brightness.dark ? 0.32 : 0.08,
                      ),
                      blurRadius: 24,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: dot,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      n > 99 ? '99+' : '$n',
                      style: inspectorMono(
                        context,
                        size: 13,
                        height: 1,
                        weight: FontWeight.w500,
                        color: p.text,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
