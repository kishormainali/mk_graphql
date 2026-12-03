import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:gql/ast.dart' show OperationType;

import '../export/call_export.dart';
import '../mk_graphql_inspector.dart';
import '../model/inspected_call.dart';
import 'glyphs.dart';
import 'inspector_scope.dart';
import 'inspector_theme.dart';
import 'ui_helpers.dart';

Future<void> _copy(BuildContext context, String text, String label) async {
  final messenger = ScaffoldMessenger.of(context);
  await Clipboard.setData(ClipboardData(text: text));
  if (!context.mounted) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text('Copied $label')));
}

/// "Copy cURL" and "Copy JSON" buttons for [call].
List<Widget> _copyActions(
  BuildContext context,
  MkGraphQLInspector inspector,
  InspectedCall call,
) => [
  Tooltip(
    message: 'Copy cURL',
    child: TextButton(
      child: const Text('cURL'),
      onPressed: () => _copy(
        context,
        toCurl(
          call,
          endpoint: inspector.endpoint ?? kPlaceholderEndpoint,
          redaction: inspector.redaction,
        ),
        'cURL',
      ),
    ),
  ),
  const SizedBox(width: 4),
  Tooltip(
    message: 'Copy JSON',
    child: TextButton(
      child: const Text('JSON'),
      onPressed: () => _copy(context, toJson(call), 'JSON'),
    ),
  ),
];

/// Shows one [InspectedCall] as a full page: the [InspectorCallView] under
/// an app bar with a back button and the copy actions.
///
/// The list page shows calls in a bottom sheet on phones and in a side panel
/// on wide screens; push this page to show a call on its own.
class InspectorDetailPage extends StatelessWidget {
  /// Creates the detail page for [call].
  const InspectorDetailPage({
    super.key,
    required this.inspector,
    required this.call,
  });

  /// The inspector the call belongs to.
  final MkGraphQLInspector inspector;

  /// The call to show.
  final InspectedCall call;

  @override
  Widget build(BuildContext context) {
    return _CountsAsOpen(
      inspector: inspector,
      child: InspectorScope(
        themeMode: inspector.themeMode,
        child: ScaffoldMessenger(
          child: Builder(
            builder: (context) => Scaffold(
              appBar: AppBar(
                automaticallyImplyLeading: false,
                leading: inspectorBackButton(context),
                title: Text(
                  call.operationName,
                  overflow: TextOverflow.ellipsis,
                ),
                actions: [
                  ..._copyActions(context, inspector, call),
                  const SizedBox(width: 8),
                ],
              ),
              body: InspectorCallView(inspector: inspector, call: call),
            ),
          ),
        ),
      ),
    );
  }
}

/// The detail of one [InspectedCall]: a summary with its duration, status
/// and place on the timeline of its screen visit, then Request, Response
/// and (for subscriptions) Events tabs.
///
/// With [showHeader] it also shows the operation name and the copy actions
/// on top, for use inside a sheet or a panel; [onClose] adds a close button
/// there. Updates live while the call is pending, and keeps showing the
/// last known data when the call is cleared or evicted from the store.
class InspectorCallView extends StatelessWidget {
  /// Creates the view for [call].
  const InspectorCallView({
    super.key,
    required this.inspector,
    required this.call,
    this.showHeader = false,
    this.onClose,
  });

  /// The inspector the call belongs to.
  final MkGraphQLInspector inspector;

  /// The call to show.
  final InspectedCall call;

  /// Whether to show the name and copy actions on top.
  final bool showHeader;

  /// Called by the close button of the header; no button when `null`.
  final VoidCallback? onClose;

  bool get _isSubscription =>
      call.operationType == OperationType.subscription ||
      call.events.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final p = InspectorPalette.of(context);
    final tabs = [
      const Tab(text: 'Request', height: 44),
      const Tab(text: 'Response', height: 44),
      if (_isSubscription) const Tab(text: 'Events', height: 44),
    ];
    Widget body = DefaultTabController(
      key: ValueKey('inspector-call-view-${call.id}'),
      length: tabs.length,
      child: ListenableBuilder(
        listenable: inspector.store,
        builder: (context, _) => NestedScrollView(
          headerSliverBuilder: (context, _) => [
            SliverToBoxAdapter(
              child: _Summary(inspector: inspector, call: call),
            ),
            SliverPersistentHeader(
              pinned: true,
              delegate: _TabsHeader(
                TabBar(isScrollable: true, tabs: tabs),
                p.background,
              ),
            ),
          ],
          body: TabBarView(
            children: [
              _Request(inspector: inspector, call: call),
              _Response(call: call),
              if (_isSubscription) _Events(call: call),
            ],
          ),
        ),
      ),
    );
    if (!showHeader) return body;
    // Inside a sheet or panel there is no page scaffold, so this view brings
    // its own for the "Copied" snack bar.
    return ScaffoldMessenger(
      child: Scaffold(
        backgroundColor: p.background,
        body: Builder(
          builder: (context) => Column(
            children: [
              Container(
                height: 52,
                padding: const EdgeInsets.only(left: 16, right: 8),
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: p.hairline)),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        call.operationName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    ..._copyActions(context, inspector, call),
                    if (onClose != null)
                      IconButton(
                        tooltip: 'Close',
                        icon: Glyph(GlyphKind.close, color: p.textSecondary),
                        onPressed: onClose,
                      ),
                  ],
                ),
              ),
              Expanded(child: body),
            ],
          ),
        ),
      ),
    );
  }
}

class _TabsHeader extends SliverPersistentHeaderDelegate {
  _TabsHeader(this.tabBar, this.background);

  final TabBar tabBar;
  final Color background;

  @override
  double get minExtent => 44;

  @override
  double get maxExtent => 44;

  @override
  Widget build(BuildContext context, double shrink, bool overlaps) =>
      ColoredBox(
        color: background,
        child: Align(alignment: Alignment.centerLeft, child: tabBar),
      );

  @override
  bool shouldRebuild(_TabsHeader old) =>
      old.tabBar != tabBar || old.background != background;
}

class _Summary extends StatelessWidget {
  const _Summary({required this.inspector, required this.call});

  final MkGraphQLInspector inspector;
  final InspectedCall call;

  @override
  Widget build(BuildContext context) {
    final p = InspectorPalette.of(context);
    final theme = Theme.of(context);
    final pending = call.status == InspectedStatus.pending;
    final meta = <String>[
      if (call.httpStatus != null) 'HTTP ${call.httpStatus}',
      formatTime(call.startedAt),
      '#${call.id}',
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              TypeTag(call.operationType),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  typeLabel(call.operationType),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall,
                ),
              ),
              const SizedBox(width: 12),
              StatusDot(call.status),
              const SizedBox(width: 8),
              // Capped rather than flexible, so it stays at the right edge
              // instead of sharing the free space with the type label.
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 160),
                child: Text(
                  statusLabel(call.status),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: isFailure(call.status) ? p.negative : p.text,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            pending ? 'Waiting' : formatDuration(call.duration),
            style: inspectorMono(
              context,
              size: 28,
              height: 1,
              weight: FontWeight.w500,
              color: pending ? p.accent : p.text,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            meta.join(' · '),
            style: inspectorMono(context, color: p.textMuted),
          ),
          if (call.transportError != null) ...[
            const SizedBox(height: 16),
            _ErrorBox(text: call.transportError!),
          ],
          if (call.screen != null) ...[
            const SizedBox(height: 20),
            _VisitTimeline(inspector: inspector, call: call),
          ],
        ],
      ),
    );
  }
}

class _ErrorBox extends StatelessWidget {
  const _ErrorBox({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final p = InspectorPalette.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.negative.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: p.negative.withValues(alpha: 0.24)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Transport error',
            style: Theme.of(context).textTheme.labelLarge
                ?.copyWith(color: p.negative),
          ),
          const SizedBox(height: 4),
          SelectableText(
            text,
            style: inspectorMono(context, height: 18 / 12, color: p.text),
          ),
        ],
      ),
    );
  }
}

/// The calls of the same screen visit as bars on one time axis, with this
/// call in the accent colour.
class _VisitTimeline extends StatelessWidget {
  const _VisitTimeline({required this.inspector, required this.call});

  final MkGraphQLInspector inspector;
  final InspectedCall call;

  static const int _maxRows = 6;

  @override
  Widget build(BuildContext context) {
    final p = InspectorPalette.of(context);
    final theme = Theme.of(context);
    final now = DateTime.now();
    final visit = inspector.store.calls
        .where((c) => c.visitId != null && c.visitId == call.visitId)
        .toList()
        .reversed
        .toList();
    if (!visit.any((c) => identical(c, call))) visit.add(call);
    final start = visit.first.startedAt;
    var end = start;
    for (final c in visit) {
      final e = c.startedAt.add(elapsedOf(c, now));
      if (e.isAfter(end)) end = e;
    }
    final span = end.difference(start).inMicroseconds;
    // Keep this call visible when the visit has many calls.
    final index = visit.indexWhere((c) => identical(c, call));
    final from = (index - _maxRows + 1).clamp(0, visit.length);
    final shown = visit.skip(from).take(_maxRows).toList();
    final hidden = visit.length - shown.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionLabel(
          'On ${call.screen}',
          trailing: Text(
            '${visit.length} ${visit.length == 1 ? 'call' : 'calls'} '
            'this visit',
            style: inspectorMono(context, color: p.textMuted),
          ),
        ),
        for (final c in shown)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              children: [
                SizedBox(
                  width: 112,
                  child: Text(
                    c.operationName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: identical(c, call) ? p.text : p.textMuted,
                      fontWeight: identical(c, call)
                          ? FontWeight.w500
                          : FontWeight.w400,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TimingBar(
                    start: span <= 0
                        ? 0
                        : c.startedAt.difference(start).inMicroseconds / span,
                    width: span <= 0
                        ? 1
                        : elapsedOf(c, now).inMicroseconds / span,
                    color: identical(c, call)
                        ? p.accent
                        : barColor(p, c.status),
                  ),
                ),
              ],
            ),
          ),
        if (hidden > 0)
          Text(
            '$hidden more ${hidden == 1 ? 'call' : 'calls'} on this visit',
            style: theme.textTheme.labelSmall,
          ),
      ],
    );
  }
}

Widget _page(List<Widget> children) => Builder(
  builder: (context) => ListView(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
    children: children,
  ),
);

class _Block extends StatelessWidget {
  const _Block(this.label, this.child, {this.trailing});

  final String label;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionLabel(label, trailing: trailing),
        child,
      ],
    ),
  );
}

class _Request extends StatelessWidget {
  const _Request({required this.inspector, required this.call});

  final MkGraphQLInspector inspector;
  final InspectedCall call;

  @override
  Widget build(BuildContext context) {
    final p = InspectorPalette.of(context);
    final endpoint = inspector.redaction.text(
      inspector.endpoint ?? kPlaceholderEndpoint,
      maxLength: null,
    );
    return _page([
      _Block(
        'Endpoint',
        SelectableText(
          endpoint,
          style: inspectorMono(context, size: 13, color: p.text),
        ),
      ),
      _Block('Document', CodeText(call.document)),
      _Block(
        'Variables',
        call.variables.isEmpty
            ? const EmptyLine('No variables')
            : CodeText(prettyJson(call.variables)),
      ),
      _Block(
        'Headers',
        call.requestHeaders.isEmpty
            ? const EmptyLine('No headers')
            : Column(
                children: [
                  for (final e in call.requestHeaders.entries)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 128,
                            child: Text(
                              e.key,
                              style: inspectorMono(context, color: p.textMuted),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: SelectableText(
                              e.value,
                              style: inspectorMono(context, color: p.text),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
      ),
    ]);
  }
}

class _Response extends StatelessWidget {
  const _Response({required this.call});

  final InspectedCall call;

  @override
  Widget build(BuildContext context) {
    final p = InspectorPalette.of(context);
    final pending = call.status == InspectedStatus.pending;
    return _page([
      _Block(
        'Data',
        call.responseData != null
            ? CodeText(prettyJson(call.responseData))
            : EmptyLine(pending ? 'Waiting for a response' : 'No data'),
      ),
      _Block(
        'Errors',
        call.errors.isEmpty
            ? const EmptyLine('No errors')
            : CodeText(prettyJson(call.errors)),
        trailing: call.errors.isEmpty
            ? null
            : Text(
                '${call.errors.length}',
                style: inspectorMono(context, color: p.negative),
              ),
      ),
    ]);
  }
}

class _Events extends StatelessWidget {
  const _Events({required this.call});

  final InspectedCall call;

  @override
  Widget build(BuildContext context) {
    final p = InspectorPalette.of(context);
    if (call.events.isEmpty) {
      return _page([const EmptyLine('No events yet')]);
    }
    return _page([
      SectionLabel(
        'Events (${call.events.length})',
        trailing: Text('oldest first', style: inspectorMono(context)),
      ),
      for (final e in call.events)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    formatTime(e.at),
                    style: inspectorMono(context, color: p.textMuted),
                  ),
                  if (e.errors.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Text(
                      '${e.errors.length} errors',
                      style: inspectorMono(context, color: p.negative),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 4),
              CodeText(
                prettyJson({
                  if (e.data != null) 'data': e.data,
                  if (e.errors.isNotEmpty) 'errors': e.errors,
                }),
                maxChars: 5000,
              ),
            ],
          ),
        ),
    ]);
  }
}

class _CountsAsOpen extends StatefulWidget {
  const _CountsAsOpen({required this.inspector, required this.child});

  final MkGraphQLInspector inspector;
  final Widget child;

  @override
  State<_CountsAsOpen> createState() => _CountsAsOpenState();
}

class _CountsAsOpenState extends State<_CountsAsOpen> {
  @override
  void initState() {
    super.initState();
    markPageOpen(widget.inspector, 1);
  }

  @override
  void dispose() {
    markPageOpen(widget.inspector, -1);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
