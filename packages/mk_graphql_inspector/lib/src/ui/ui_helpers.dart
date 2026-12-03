import 'package:material_ui/material_ui.dart';

import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:gql/ast.dart' show OperationType;

import '../mk_graphql_inspector.dart';
import '../model/inspected_call.dart';
import 'glyphs.dart';
import 'inspector_theme.dart';

/// Placeholder endpoint used by "Copy cURL" when none was configured.
const String kPlaceholderEndpoint = 'https://<your-endpoint>/graphql';

/// Maximum number of characters of a JSON/text block rendered inline.
const int kMaxDisplayChars = 50000;

/// Human readable label of [s].
String statusLabel(InspectedStatus s) => switch (s) {
  InspectedStatus.pending => 'Pending',
  InspectedStatus.ok => 'OK',
  InspectedStatus.graphqlError => 'GraphQL error',
  InspectedStatus.transportError => 'Transport error',
  InspectedStatus.cancelled => 'Cancelled',
};

/// Whether [s] counts as a failure.
bool isFailure(InspectedStatus s) =>
    s == InspectedStatus.graphqlError || s == InspectedStatus.transportError;

/// Display name of an operation type, like `Query`.
String typeLabel(OperationType t) => switch (t) {
  OperationType.query => 'Query',
  OperationType.mutation => 'Mutation',
  OperationType.subscription => 'Subscription',
};

String _two(int n) => n.toString().padLeft(2, '0');

/// Local time of day as `HH:mm:ss.SSS`.
String formatTime(DateTime t) {
  final l = t.toLocal();
  return '${_two(l.hour)}:${_two(l.minute)}:${_two(l.second)}'
      '.${l.millisecond.toString().padLeft(3, '0')}';
}

/// Local time of day as `HH:mm:ss`.
String formatClock(DateTime t) {
  final l = t.toLocal();
  return '${_two(l.hour)}:${_two(l.minute)}:${_two(l.second)}';
}

/// Duration in milliseconds, or `-` while unknown.
String formatDuration(Duration? d) =>
    d == null ? '-' : '${d.inMilliseconds} ms';

/// Elapsed time of [call]: its duration, or the time since it started while
/// it is still running.
Duration elapsedOf(InspectedCall call, DateTime now) =>
    call.duration ?? now.difference(call.startedAt);

/// Keycap with the first letter of the operation type: `Q`, `M` or `S`.
class TypeTag extends StatelessWidget {
  /// Creates the tag for [type].
  const TypeTag(this.type, {super.key});

  /// The operation type.
  final OperationType type;

  @override
  Widget build(BuildContext context) {
    final p = InspectorPalette.of(context);
    return Tooltip(
      message: typeLabel(type),
      excludeFromSemantics: true,
      child: Container(
        width: 20,
        height: 20,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: p.raised,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: p.hairline),
        ),
        child: Text(
          typeLabel(type)[0],
          style: inspectorMono(
            context,
            size: 11,
            height: 1,
            weight: FontWeight.w500,
            color: p.textSecondary,
          ),
        ),
      ),
    );
  }
}

/// Six pixel dot in the colour of a status.
class StatusDot extends StatelessWidget {
  /// Creates the dot for [status].
  const StatusDot(this.status, {super.key});

  /// The status shown.
  final InspectedStatus status;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 6,
      height: 6,
      decoration: BoxDecoration(
        color: InspectorPalette.of(context).status(status),
        shape: BoxShape.circle,
      ),
    );
  }
}

/// Colour of the timing bar of [status]: neutral for finished calls, so the
/// failed and live ones stand out.
Color barColor(InspectorPalette p, InspectedStatus status) => switch (status) {
  InspectedStatus.graphqlError || InspectedStatus.transportError => p.negative,
  InspectedStatus.pending => p.accent,
  InspectedStatus.ok => p.textMuted.withValues(alpha: 0.7),
  InspectedStatus.cancelled => p.textMuted.withValues(alpha: 0.35),
};

/// A 4px track with a bar starting at [start] and [width] long, both as
/// fractions of the track.
class TimingBar extends StatelessWidget {
  /// Creates a bar.
  const TimingBar({
    super.key,
    required this.start,
    required this.width,
    required this.color,
  });

  /// Offset of the bar, 0 to 1.
  final double start;

  /// Length of the bar, 0 to 1.
  final double width;

  /// Bar colour.
  final Color color;

  @override
  Widget build(BuildContext context) {
    final p = InspectorPalette.of(context);
    return SizedBox(
      height: 4,
      child: LayoutBuilder(
        builder: (context, box) {
          final w = box.maxWidth.isFinite ? box.maxWidth : 0.0;
          // A bar is at least 8 px (or the whole track, if shorter) so a
          // short call still reads as a bar, not a dot. When that minimum
          // does not fit after its start, the bar slides left to end at the
          // track's end; it never overflows and never throws.
          final minW = math.min(8.0, w);
          final barW = (width.clamp(0.0, 1.0) * w).clamp(minW, w);
          final left = (start.clamp(0.0, 1.0) * w).clamp(0.0, w - barW);
          return Stack(
            children: [
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: p.hairline,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Positioned(
                left: left,
                top: 0,
                bottom: 0,
                width: barW,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Small muted label above a block, like `Variables`.
class SectionLabel extends StatelessWidget {
  /// Creates a label.
  const SectionLabel(this.text, {super.key, this.trailing});

  /// The label.
  final String text;

  /// Optional widget at the end of the row.
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Expanded(
            child: Text(text, style: Theme.of(context).textTheme.labelMedium),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// A line of muted text standing in for an empty block, like `No variables`.
class EmptyLine extends StatelessWidget {
  /// Creates the line.
  const EmptyLine(this.text, {super.key});

  /// The text.
  final String text;

  @override
  Widget build(BuildContext context) =>
      Text(text, style: Theme.of(context).textTheme.labelSmall);
}

/// Selectable monospace block on a surface, capped at [maxChars] with a
/// truncation footer.
class CodeText extends StatelessWidget {
  /// Creates a capped, selectable monospace block.
  const CodeText(this.text, {super.key, this.maxChars = kMaxDisplayChars});

  /// The full text.
  final String text;

  /// Display cap.
  final int maxChars;

  @override
  Widget build(BuildContext context) {
    final p = InspectorPalette.of(context);
    final truncated = text.length > maxChars;
    final shown = truncated ? text.substring(0, maxChars) : text;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: p.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectableText(
            shown,
            style: inspectorMono(context, height: 18 / 12, color: p.text),
          ),
          if (truncated)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '${text.length - maxChars} more characters not shown. '
                'Copy JSON for the full payload',
                style: Theme.of(context).textTheme.labelSmall,
              ),
            ),
        ],
      ),
    );
  }
}

/// Centered title and one line of explanation, for empty lists.
class EmptyState extends StatelessWidget {
  /// Creates the empty state.
  const EmptyState({super.key, required this.title, required this.detail});

  /// What is empty.
  final String title;

  /// What to do about it.
  final String detail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(title, style: theme.textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(
              detail,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

/// Back button drawn without the MaterialIcons font, or `null` when there is
/// nothing to go back to.
Widget? inspectorBackButton(BuildContext context) {
  if (!(ModalRoute.of(context)?.canPop ?? false)) return null;
  return IconButton(
    tooltip: 'Back',
    icon: Glyph(
      GlyphKind.chevronLeft,
      size: 20,
      color: InspectorPalette.of(context).text,
    ),
    onPressed: () => Navigator.of(context).maybePop(),
  );
}

/// Counts an inspector page in or out, so the overlay can hide its handle.
///
/// Pages call this from `initState` and `dispose`, where notifying the
/// overlay would rebuild it mid-build, so the change is applied after the
/// current frame. Never throws, also after the inspector was disposed.
void markPageOpen(MkGraphQLInspector inspector, int delta) {
  void apply() {
    try {
      final n = inspector.pagesOpen.value + delta;
      inspector.pagesOpen.value = n < 0 ? 0 : n;
    } catch (_) {}
  }

  try {
    final binding = SchedulerBinding.instance;
    binding.addPostFrameCallback((_) => apply());
    binding.ensureVisualUpdate();
  } catch (_) {
    apply();
  }
}
