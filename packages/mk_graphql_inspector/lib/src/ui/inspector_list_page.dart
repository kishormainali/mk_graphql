// The Flutter SDK still ships Material; the replacement package is not an SDK
// dependency, so the deprecation is acknowledged here.
// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:gql/ast.dart' show OperationType;

import '../mk_graphql_inspector.dart';
import '../model/inspected_call.dart';
import '../screen/screen_tracker.dart';
import 'call_groups.dart';
import 'glyphs.dart';
import 'inspector_detail_page.dart';
import 'inspector_scope.dart';
import 'inspector_theme.dart';
import 'ui_helpers.dart';

enum _StatusFilter { all, failed, pending }

/// Lists the calls recorded by an inspector.
///
/// The Timeline tab groups calls by the screen visit that made them, newest
/// visit first, each drawn as a waterfall on the visit's own time axis. The
/// Screens tab sums calls up per screen. Tapping a call opens an
/// [InspectorDetailPage].
class InspectorListPage extends StatefulWidget {
  /// Creates the list page for [inspector].
  const InspectorListPage({super.key, required this.inspector});

  /// The inspector whose calls are shown.
  final MkGraphQLInspector inspector;

  @override
  State<InspectorListPage> createState() => _InspectorListPageState();
}

class _InspectorListPageState extends State<InspectorListPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 2, vsync: this);
  String _query = '';
  final Set<OperationType> _types = <OperationType>{};
  _StatusFilter _status = _StatusFilter.all;
  String? _screen;

  @override
  void initState() {
    super.initState();
    markPageOpen(widget.inspector, 1);
  }

  @override
  void dispose() {
    markPageOpen(widget.inspector, -1);
    _tabs.dispose();
    super.dispose();
  }

  bool _matches(InspectedCall c) {
    if (_query.isNotEmpty) {
      final q = _query.toLowerCase();
      final inName = c.operationName.toLowerCase().contains(q);
      final inScreen = c.screen?.toLowerCase().contains(q) ?? false;
      if (!inName && !inScreen) return false;
    }
    if (_types.isNotEmpty && !_types.contains(c.operationType)) return false;
    if (_screen != null && c.screen != _screen) return false;
    return switch (_status) {
      _StatusFilter.all => true,
      _StatusFilter.failed => isFailure(c.status),
      _StatusFilter.pending => c.status == InspectedStatus.pending,
    };
  }

  void _showScreen(String name) {
    setState(() => _screen = name);
    _tabs.animateTo(0);
  }

  @override
  Widget build(BuildContext context) {
    final inspector = widget.inspector;
    return InspectorScope(
      child: ListenableBuilder(
        listenable: Listenable.merge([
          inspector.store,
          inspector.enabledListenable,
        ]),
        builder: (context, _) {
          final enabled = inspector.isEnabled;
          final all = enabled ? inspector.store.calls : const <InspectedCall>[];
          final p = InspectorPalette.of(context);
          return Scaffold(
            appBar: AppBar(
              automaticallyImplyLeading: false,
              leading: inspectorBackButton(context),
              title: Row(
                children: [
                  const Text('Requests'),
                  const SizedBox(width: 8),
                  Text(
                    '${all.length}',
                    style: inspectorMono(context, size: 13, color: p.textMuted),
                  ),
                ],
              ),
              actions: [
                IconButton(
                  tooltip: 'Clear',
                  icon: Glyph(GlyphKind.trash, color: p.textSecondary),
                  onPressed: inspector.store.clear,
                ),
                const SizedBox(width: 4),
              ],
              bottom: PreferredSize(
                preferredSize: const Size.fromHeight(44),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: TabBar(
                    controller: _tabs,
                    isScrollable: true,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    tabs: const [
                      Tab(text: 'Timeline', height: 44),
                      Tab(text: 'Screens', height: 44),
                    ],
                  ),
                ),
              ),
            ),
            body: TabBarView(
              controller: _tabs,
              children: [
                _timeline(context, enabled, all),
                _screens(context, enabled, all),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _timeline(
    BuildContext context,
    bool enabled,
    List<InspectedCall> all,
  ) {
    final calls = all.where(_matches).toList();
    final Widget body;
    if (!enabled) {
      body = const EmptyState(
        title: 'Recording is off',
        detail: 'Turn on the inspector flag to record requests',
      );
    } else if (all.isEmpty) {
      body = const EmptyState(
        title: 'No requests yet',
        detail: 'Calls appear here as your app makes them',
      );
    } else if (calls.isEmpty) {
      body = const EmptyState(
        title: 'No matching requests',
        detail: 'Change the search or the filters',
      );
    } else {
      body = _CallList(inspector: widget.inspector, calls: calls);
    }
    return Column(
      children: [
        _Filters(
          onQuery: (v) => setState(() => _query = v.trim()),
          types: _types,
          onType: (t) => setState(
            () => _types.contains(t) ? _types.remove(t) : _types.add(t),
          ),
          status: _status,
          onStatus: (s) => setState(() => _status = s),
          screen: _screen,
          onClearScreen: () => setState(() => _screen = null),
        ),
        Expanded(child: body),
      ],
    );
  }

  Widget _screens(BuildContext context, bool enabled, List<InspectedCall> all) {
    if (!enabled) {
      return const EmptyState(
        title: 'Recording is off',
        detail: 'Turn on the inspector flag to record requests',
      );
    }
    final summaries = summarizeScreens(all);
    if (summaries.isEmpty) {
      return const EmptyState(
        title: 'No screens tracked',
        detail:
            'Add inspector.navigatorObserver() to your navigator, or call '
            'inspector.setScreen(), to group calls by screen',
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: summaries.length,
      separatorBuilder: (_, _) => const SizedBox(height: 2),
      itemBuilder: (context, i) => _ScreenRow(
        summary: summaries[i],
        onTap: () => _showScreen(summaries[i].name),
      ),
    );
  }
}

class _Filters extends StatelessWidget {
  const _Filters({
    required this.onQuery,
    required this.types,
    required this.onType,
    required this.status,
    required this.onStatus,
    required this.screen,
    required this.onClearScreen,
  });

  final ValueChanged<String> onQuery;
  final Set<OperationType> types;
  final ValueChanged<OperationType> onType;
  final _StatusFilter status;
  final ValueChanged<_StatusFilter> onStatus;
  final String? screen;
  final VoidCallback onClearScreen;

  @override
  Widget build(BuildContext context) {
    final p = InspectorPalette.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: p.hairline)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            key: const Key('inspector-search'),
            style: Theme.of(context).textTheme.bodyMedium,
            decoration: InputDecoration(
              hintText: 'Search',
              prefixIcon: Padding(
                padding: const EdgeInsets.only(left: 12, right: 8),
                child: Glyph(GlyphKind.search, size: 16, color: p.textMuted),
              ),
              prefixIconConstraints: const BoxConstraints(minWidth: 36),
            ),
            onChanged: onQuery,
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 4,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final t in OperationType.values)
                _Toggle(
                  label: typeLabel(t),
                  selected: types.contains(t),
                  onTap: () => onType(t),
                ),
              const SizedBox(width: 8),
              for (final s in _StatusFilter.values)
                _Toggle(
                  label: switch (s) {
                    _StatusFilter.all => 'All',
                    _StatusFilter.failed => 'Failed',
                    _StatusFilter.pending => 'Pending',
                  },
                  selected: status == s,
                  onTap: () => onStatus(s),
                ),
            ],
          ),
          if (screen != null) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Text('Screen', style: Theme.of(context).textTheme.labelMedium),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    screen!,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                ),
                IconButton(
                  tooltip: 'Show all screens',
                  visualDensity: VisualDensity.compact,
                  iconSize: 16,
                  icon: Glyph(GlyphKind.close, size: 16, color: p.textMuted),
                  onPressed: onClearScreen,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _Toggle extends StatelessWidget {
  const _Toggle({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = InspectorPalette.of(context);
    return Semantics(
      key: ValueKey('inspector-filter-${label.toLowerCase()}'),
      button: true,
      selected: selected,
      child: Material(
        color: selected ? p.raised : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(6),
          side: BorderSide(color: selected ? p.hairline : Colors.transparent),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: onTap,
          // Center with widthFactor 1 keeps the toggle as wide as its label;
          // an aligned Container would fill the whole Wrap row.
          child: SizedBox(
            height: 28,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Center(
                widthFactor: 1,
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 13,
                    height: 18 / 13,
                    fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
                    color: selected ? p.text : p.textSecondary,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

sealed class _Item {}

class _HeaderItem extends _Item {
  _HeaderItem(this.group);
  final VisitGroup group;
}

class _CallItem extends _Item {
  _CallItem(this.call, this.start, this.width);
  final InspectedCall call;
  final double start;
  final double width;
}

class _CallList extends StatelessWidget {
  const _CallList({required this.inspector, required this.calls});

  final MkGraphQLInspector inspector;
  final List<InspectedCall> calls;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final items = <_Item>[];
    if (calls.every((c) => c.visitId == null)) {
      // No screen tracked: a flat list, newest first, bars by duration.
      var longest = 1;
      for (final c in calls) {
        final ms = elapsedOf(c, now).inMilliseconds;
        if (ms > longest) longest = ms;
      }
      for (final c in calls) {
        items.add(_CallItem(c, 0, elapsedOf(c, now).inMilliseconds / longest));
      }
    } else {
      for (final g in groupByVisit(calls)) {
        items.add(_HeaderItem(g));
        final start = g.start;
        final span = g.end(now).difference(start).inMicroseconds;
        for (final c in g.calls) {
          final offset = c.startedAt.difference(start).inMicroseconds;
          final length = elapsedOf(c, now).inMicroseconds;
          items.add(
            span <= 0
                ? _CallItem(c, 0, 1)
                : _CallItem(c, offset / span, length / span),
          );
        }
      }
    }
    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 24),
      itemCount: items.length,
      itemBuilder: (context, i) => switch (items[i]) {
        _HeaderItem(:final group) => _VisitHeader(group: group, now: now),
        _CallItem(:final call, :final start, :final width) => _CallRow(
          inspector: inspector,
          call: call,
          start: start,
          width: width,
        ),
      },
    );
  }
}

class _VisitHeader extends StatelessWidget {
  const _VisitHeader({required this.group, required this.now});

  final VisitGroup group;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final p = InspectorPalette.of(context);
    final theme = Theme.of(context);
    final n = group.calls.length;
    final failed = group.failed;
    final span = group.end(now).difference(group.start);
    final meta = inspectorMono(context, color: p.textMuted);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            group.screen ?? 'No screen',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: 2),
          Text.rich(
            TextSpan(
              style: meta,
              children: [
                TextSpan(text: '${formatClock(group.start)} · '),
                TextSpan(text: n == 1 ? '1 call' : '$n calls'),
                if (failed > 0)
                  TextSpan(
                    text: ' · $failed failed',
                    style: meta.copyWith(color: p.negative),
                  ),
                TextSpan(text: ' · ${span.inMilliseconds} ms'),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CallRow extends StatelessWidget {
  const _CallRow({
    required this.inspector,
    required this.call,
    required this.start,
    required this.width,
  });

  final MkGraphQLInspector inspector;
  final InspectedCall call;
  final double start;
  final double width;

  @override
  Widget build(BuildContext context) {
    final p = InspectorPalette.of(context);
    final theme = Theme.of(context);
    final failed = isFailure(call.status);
    return InkWell(
      key: ValueKey('inspector-call-${call.id}'),
      onTap: () => Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          settings: const RouteSettings(name: '${kInspectorRoutePrefix}call'),
          builder: (_) => InspectorDetailPage(inspector: inspector, call: call),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        child: Column(
          children: [
            Row(
              children: [
                TypeTag(call.operationType),
                const SizedBox(width: 10),
                StatusDot(call.status),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    call.operationName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w500,
                      color: failed ? p.negative : p.text,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  call.status == InspectedStatus.pending
                      ? 'Pending'
                      : formatDuration(call.duration),
                  style: inspectorMono(
                    context,
                    color: call.status == InspectedStatus.pending
                        ? p.accent
                        : p.textSecondary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.only(left: 44),
              child: Row(
                children: [
                  Expanded(
                    child: TimingBar(
                      start: start,
                      width: width,
                      color: barColor(p, call.status),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    call.httpStatus != null
                        ? 'HTTP ${call.httpStatus}'
                        : statusLabel(call.status),
                    style: inspectorMono(context, color: p.textMuted),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ScreenRow extends StatelessWidget {
  const _ScreenRow({required this.summary, required this.onTap});

  final ScreenSummary summary;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = InspectorPalette.of(context);
    final theme = Theme.of(context);
    final meta = inspectorMono(context, color: p.textMuted);
    final s = summary;
    return InkWell(
      key: ValueKey('inspector-screen-${s.name}'),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    s.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 2),
                  Text.rich(
                    TextSpan(
                      style: meta,
                      children: [
                        TextSpan(
                          text: s.visits == 1
                              ? '1 visit'
                              : '${s.visits} visits',
                        ),
                        TextSpan(
                          text: s.calls == 1
                              ? ' · 1 call'
                              : ' · ${s.calls} calls',
                        ),
                        if (s.failed > 0)
                          TextSpan(
                            text: ' · ${s.failed} failed',
                            style: meta.copyWith(color: p.negative),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  formatDuration(s.slowest),
                  style: inspectorMono(context, size: 13, color: p.text),
                ),
                const SizedBox(height: 2),
                Text('slowest', style: meta),
              ],
            ),
            const SizedBox(width: 8),
            Glyph(GlyphKind.chevronRight, color: p.textMuted),
          ],
        ),
      ),
    );
  }
}
