// The Flutter SDK still ships Material; the replacement package is not an SDK
// dependency, so the deprecation is acknowledged here.
// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';

import '../model/inspected_call.dart';

/// Placeholder endpoint used by "Copy cURL" when none was configured.
const String kPlaceholderEndpoint = 'https://<your-endpoint>/graphql';

/// Text shown for a missing value.
const String kNotAvailable = 'not available';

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

/// Theme based colour of [s].
Color statusColor(InspectedStatus s, ColorScheme scheme) => switch (s) {
  InspectedStatus.ok => scheme.primary,
  InspectedStatus.graphqlError ||
  InspectedStatus.transportError => scheme.error,
  InspectedStatus.pending => scheme.tertiary,
  InspectedStatus.cancelled => scheme.outline,
};

/// Icon of [s].
IconData statusIcon(InspectedStatus s) => switch (s) {
  InspectedStatus.ok => Icons.check_circle_outline,
  InspectedStatus.graphqlError => Icons.error_outline,
  InspectedStatus.transportError => Icons.cloud_off_outlined,
  InspectedStatus.pending => Icons.hourglass_empty,
  InspectedStatus.cancelled => Icons.cancel_outlined,
};

String _two(int n) => n.toString().padLeft(2, '0');

/// Local time of day as `HH:mm:ss.SSS`.
String formatTime(DateTime t) {
  final l = t.toLocal();
  return '${_two(l.hour)}:${_two(l.minute)}:${_two(l.second)}'
      '.${l.millisecond.toString().padLeft(3, '0')}';
}

/// Duration in milliseconds, or `-` while unknown.
String formatDuration(Duration? d) =>
    d == null ? '-' : '${d.inMilliseconds} ms';

/// Selectable monospace text capped at [maxChars] with a truncation footer.
class CodeText extends StatelessWidget {
  /// Creates a capped, selectable monospace block.
  const CodeText(this.text, {super.key, this.maxChars = kMaxDisplayChars});

  /// The full text.
  final String text;

  /// Display cap.
  final int maxChars;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final truncated = text.length > maxChars;
    final shown = truncated ? text.substring(0, maxChars) : text;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SelectableText(
          shown,
          style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
        ),
        if (truncated)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              '…(truncated, ${text.length - maxChars} more characters; '
              'use Copy JSON for the full payload)',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
          ),
      ],
    );
  }
}
