import 'package:gql/ast.dart' show OperationType;
import 'package:material_ui/material_ui.dart';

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

/// Width from which the list page shows the selected call beside the list
/// instead of in a bottom sheet.
const double kInspectorSplitBreakpoint = 840;

/// Lists the calls recorded by an inspector.
///
/// The Timeline tab groups calls by the screen visit that made them, newest
/// visit first, each drawn as a waterfall on the visit's own time axis; the
/// Screens tab sums calls up per screen. Both start with the number of
/// calls, the failures and the 95th percentile duration.
///
/// On phones visits are cards and a call opens in a bottom sheet. From
/// [kInspectorSplitBreakpoint] wide, calls are dense rows and the selected
/// call shows in a panel beside them.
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
  InspectedCall? _selected;

  /// Visits whose calls are hidden, by visit id.
  final Set<int> _collapsed = <int>{};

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

  void _clear() {
    widget.inspector.store.clear();
    setState(() => _selected = null);
  }

  /// Opens [call] in a bottom sheet.
  ///
  /// Uses a widgets-layer route rather than `showModalBottomSheet`: that
  /// builds its own Material widgets in the host's navigator, which has no
  /// `material_ui` localizations under an SDK `MaterialApp` or a bare
  /// `WidgetsApp`. Here the whole sheet sits inside [InspectorScope].
  void _openSheet(BuildContext context, InspectedCall call) {
    final p = InspectorPalette.of(context);
    Navigator.of(context).push(
      RawDialogRoute<void>(
        settings: const RouteSettings(name: '${kInspectorRoutePrefix}call'),
        barrierDismissible: true,
        barrierLabel: 'Close',
        barrierColor: Colors.black.withValues(alpha: 0.4),
        transitionDuration: const Duration(milliseconds: 320),
        transitionBuilder: (context, animation, _, child) => SlideTransition(
          position: Tween(begin: const Offset(0, 1), end: Offset.zero).animate(
            CurvedAnimation(
              parent: animation,
              curve: const Cubic(0.22, 1, 0.36, 1),
              reverseCurve: Curves.easeIn,
            ),
          ),
          child: child,
        ),
        pageBuilder: (sheetContext, _, _) => InspectorScope(
          themeMode: widget.inspector.themeMode,
          child: _Sheet(
            palette: p,
            onClose: () => Navigator.of(sheetContext).pop(),
            child: InspectorCallView(
              inspector: widget.inspector,
              call: call,
              showHeader: true,
              onClose: () => Navigator.of(sheetContext).pop(),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final inspector = widget.inspector;
    return InspectorScope(
      themeMode: inspector.themeMode,
      child: ListenableBuilder(
        listenable: Listenable.merge([
          inspector.store,
          inspector.enabledListenable,
        ]),
        builder: (context, _) {
          final enabled = inspector.isEnabled;
          final all = enabled ? inspector.store.calls : const <InspectedCall>[];
          final p = InspectorPalette.of(context);
          return LayoutBuilder(
            builder: (context, box) {
              final wide = box.maxWidth >= kInspectorSplitBreakpoint;
              final lists = TabBarView(
                controller: _tabs,
                children: [
                  _timeline(context, enabled, all, wide),
                  _screens(context, enabled, all),
                ],
              );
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
                        style: inspectorMono(
                          context,
                          size: 13,
                          color: p.textMuted,
                        ),
                      ),
                    ],
                  ),
                  actions: [
                    IconButton(
                      tooltip: 'Clear',
                      icon: Glyph(GlyphKind.trash, color: p.textSecondary),
                      onPressed: _clear,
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
                body: wide
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(
                            width: (box.maxWidth * 0.42).clamp(380.0, 520.0),
                            child: lists,
                          ),
                          VerticalDivider(width: 1, color: p.hairline),
                          Expanded(child: _panel()),
                        ],
                      )
                    : lists,
              );
            },
          );
        },
      ),
    );
  }

  Widget _panel() {
    final call = _selected;
    if (call == null) {
      return const EmptyState(
        title: 'Select a request',
        detail: 'Its request, response and timing show here',
      );
    }
    return InspectorCallView(
      key: ValueKey('inspector-panel-${call.id}'),
      inspector: widget.inspector,
      call: call,
      showHeader: true,
    );
  }

  Widget _timeline(
    BuildContext context,
    bool enabled,
    List<InspectedCall> all,
    bool wide,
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
      body = _CallList(
        calls: calls,
        dense: wide,
        selected: _selected,
        collapsed: _collapsed,
        onToggle: (id) => setState(
          () => _collapsed.contains(id)
              ? _collapsed.remove(id)
              : _collapsed.add(id),
        ),
        onOpen: (c) =>
            wide ? setState(() => _selected = c) : _openSheet(context, c),
      );
    }
    return Column(
      children: [
        if (enabled && all.isNotEmpty) _Stats(calls: calls),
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

/// Bottom sheet frame: 90% of the height, rounded top, a drag handle that
/// closes it on a downward fling.
class _Sheet extends StatelessWidget {
  const _Sheet({
    required this.palette,
    required this.onClose,
    required this.child,
  });

  final InspectorPalette palette;
  final VoidCallback onClose;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final media = MediaQuery.of(context);
    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: EdgeInsets.only(top: media.padding.top + 24),
        child: SizedBox(
          height: media.size.height * 0.9,
          width: double.infinity,
          child: Material(
            color: p.background,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(16),
              ),
              side: BorderSide(color: p.hairline),
            ),
            child: Column(
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onVerticalDragEnd: (d) {
                    if ((d.primaryVelocity ?? 0) > 300) onClose();
                  },
                  child: SizedBox(
                    height: 20,
                    width: double.infinity,
                    child: Center(
                      child: Container(
                        width: 32,
                        height: 4,
                        decoration: BoxDecoration(
                          color: p.textMuted.withValues(alpha: 0.4),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                  ),
                ),
                Expanded(child: child),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Calls, failures and the 95th percentile duration of [calls].
class _Stats extends StatelessWidget {
  const _Stats({required this.calls});

  final List<InspectedCall> calls;

  @override
  Widget build(BuildContext context) {
    final p = InspectorPalette.of(context);
    final failed = calls.where((c) => isFailure(c.status)).length;
    final durations =
        calls.map((c) => c.duration?.inMilliseconds).whereType<int>().toList()
          ..sort();
    final p95 = durations.isEmpty
        ? null
        : durations[((durations.length - 1) * 0.95).round()];
    Widget tile(String label, String value, {Color? color, String? unit}) =>
        Expanded(
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: p.hairline),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: Theme.of(context).textTheme.labelSmall),
                const SizedBox(height: 4),
                Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(text: value),
                      if (unit != null)
                        TextSpan(
                          text: unit,
                          style: inspectorMono(
                            context,
                            size: 12,
                            color: p.textMuted,
                          ),
                        ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: inspectorMono(
                    context,
                    size: 20,
                    height: 1,
                    weight: FontWeight.w500,
                    color: color ?? p.text,
                  ),
                ),
              ],
            ),
          ),
        );
    return Padding(
      key: const Key('inspector-stats'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Row(
        children: [
          tile('Calls', '${calls.length}'),
          const SizedBox(width: 8),
          tile('Failed', '$failed', color: failed > 0 ? p.negative : null),
          const SizedBox(width: 8),
          tile('p95', p95 == null ? '-' : '$p95', unit: ' ms'),
        ],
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
          Row(
            children: [
              _FilterMenu(
                name: 'type',
                label: switch (types.length) {
                  0 => 'Type',
                  1 => typeLabel(types.first),
                  final n => '$n types',
                },
                active: types.isNotEmpty,
                closeOnSelect: false,
                options: [
                  for (final t in OperationType.values)
                    _FilterOption(
                      label: typeLabel(t),
                      selected: types.contains(t),
                      onSelect: () => onType(t),
                    ),
                ],
              ),
              const SizedBox(width: 8),
              _FilterMenu(
                name: 'status',
                label: switch (status) {
                  _StatusFilter.all => 'Status',
                  _StatusFilter.failed => 'Failed',
                  _StatusFilter.pending => 'Pending',
                },
                active: status != _StatusFilter.all,
                closeOnSelect: true,
                options: [
                  for (final s in _StatusFilter.values)
                    _FilterOption(
                      label: switch (s) {
                        _StatusFilter.all => 'All',
                        _StatusFilter.failed => 'Failed',
                        _StatusFilter.pending => 'Pending',
                      },
                      selected: status == s,
                      onSelect: () => onStatus(s),
                    ),
                ],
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

/// One choice in a [_FilterMenu].
class _FilterOption {
  const _FilterOption({
    required this.label,
    required this.selected,
    required this.onSelect,
  });

  final String label;
  final bool selected;
  final VoidCallback onSelect;
}

/// A compact dropdown button with a menu of [options].
///
/// Built on [MenuAnchor], which draws its menu from this widget's own
/// context, so the menu stays inside [InspectorScope]. Route-based menus
/// (`PopupMenuButton`, `DropdownButton`) build in the host's navigator,
/// which has no `material_ui` localizations under an SDK `MaterialApp`.
class _FilterMenu extends StatelessWidget {
  const _FilterMenu({
    required this.name,
    required this.label,
    required this.active,
    required this.closeOnSelect,
    required this.options,
  });

  /// Used for the keys: `inspector-filter-<name>` on the button and
  /// `inspector-filter-<option>` on each option.
  final String name;

  /// Button text: the current choice.
  final String label;

  /// Whether a filter other than the default is set.
  final bool active;

  /// Single-choice menus close on select; multi-choice menus stay open.
  final bool closeOnSelect;

  final List<_FilterOption> options;

  @override
  Widget build(BuildContext context) {
    final p = InspectorPalette.of(context);
    return MenuAnchor(
      alignmentOffset: const Offset(0, 4),
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(p.surface),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        elevation: const WidgetStatePropertyAll(8),
        shadowColor: WidgetStatePropertyAll(
          Colors.black.withValues(
            alpha: p.brightness == Brightness.dark ? 0.5 : 0.12,
          ),
        ),
        padding: const WidgetStatePropertyAll(EdgeInsets.all(4)),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: p.hairline),
          ),
        ),
      ),
      menuChildren: [
        for (final o in options)
          MenuItemButton(
            key: ValueKey('inspector-filter-${o.label.toLowerCase()}'),
            closeOnActivate: closeOnSelect,
            onPressed: o.onSelect,
            style: ButtonStyle(
              minimumSize: const WidgetStatePropertyAll(Size(168, 36)),
              padding: const WidgetStatePropertyAll(
                EdgeInsets.symmetric(horizontal: 8),
              ),
              shape: WidgetStatePropertyAll(
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
              ),
              overlayColor: WidgetStatePropertyAll(
                p.text.withValues(alpha: 0.05),
              ),
            ),
            leadingIcon: SizedBox(
              width: 16,
              child: o.selected
                  ? Glyph(GlyphKind.check, size: 16, color: p.accent)
                  : null,
            ),
            child: Text(
              o.label,
              style: TextStyle(
                fontSize: 14,
                height: 20 / 14,
                fontWeight: o.selected ? FontWeight.w500 : FontWeight.w400,
                color: p.text,
              ),
            ),
          ),
      ],
      builder: (context, controller, _) => Material(
        key: ValueKey('inspector-filter-$name'),
        color: active ? p.raised : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: p.hairline),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () =>
              controller.isOpen ? controller.close() : controller.open(),
          child: SizedBox(
            height: 32,
            child: Padding(
              padding: const EdgeInsets.only(left: 12, right: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 13,
                      height: 18 / 13,
                      fontWeight: active ? FontWeight.w500 : FontWeight.w400,
                      color: active ? p.text : p.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Glyph(GlyphKind.chevronDown, size: 16, color: p.textMuted),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One call with its bar position on its visit's time axis.
class _Placed {
  _Placed(this.call, this.start, this.width);
  final InspectedCall call;
  final double start;
  final double width;
}

/// A visit (or, without screen tracking, all calls) with placed calls.
class _Section {
  _Section(this.group, this.calls);
  final VisitGroup? group;
  final List<_Placed> calls;
}

List<_Section> _sections(List<InspectedCall> calls, DateTime now) {
  if (calls.every((c) => c.visitId == null)) {
    // No screen tracked: one flat list, newest first, bars by duration.
    var longest = 1;
    for (final c in calls) {
      final ms = elapsedOf(c, now).inMilliseconds;
      if (ms > longest) longest = ms;
    }
    return [
      _Section(null, [
        for (final c in calls)
          _Placed(c, 0, elapsedOf(c, now).inMilliseconds / longest),
      ]),
    ];
  }
  return [
    for (final g in groupByVisit(calls))
      _Section(g, () {
        final span = g.end(now).difference(g.start).inMicroseconds;
        return [
          for (final c in g.calls)
            span <= 0
                ? _Placed(c, 0, 1)
                : _Placed(
                    c,
                    c.startedAt.difference(g.start).inMicroseconds / span,
                    elapsedOf(c, now).inMicroseconds / span,
                  ),
        ];
      }()),
  ];
}

class _CallList extends StatelessWidget {
  const _CallList({
    required this.calls,
    required this.dense,
    required this.selected,
    required this.collapsed,
    required this.onToggle,
    required this.onOpen,
  });

  final List<InspectedCall> calls;
  final bool dense;
  final InspectedCall? selected;

  /// Visit ids whose calls are hidden.
  final Set<int> collapsed;

  /// Collapses or expands a visit.
  final ValueChanged<int> onToggle;

  final ValueChanged<InspectedCall> onOpen;

  /// Key of a visit in [collapsed]; calls made with no screen share `-1`.
  static int keyOf(VisitGroup g) => g.visitId ?? -1;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final sections = _sections(calls, now);
    return ListView.builder(
      padding: EdgeInsets.only(top: dense ? 0 : 8, bottom: 24),
      itemCount: sections.length,
      itemBuilder: (context, i) {
        final s = sections[i];
        final group = s.group;
        final isCollapsed = group != null && collapsed.contains(keyOf(group));
        void toggle() => onToggle(keyOf(group!));
        if (dense) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (group != null)
                _VisitHeader(
                  group: group,
                  now: now,
                  collapsed: isCollapsed,
                  onToggle: toggle,
                ),
              _Collapsible(
                collapsed: isCollapsed,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final placed in s.calls)
                      _DenseRow(
                        placed: placed,
                        selected: identical(placed.call, selected),
                        onTap: () => onOpen(placed.call),
                      ),
                  ],
                ),
              ),
            ],
          );
        }
        return _VisitCard(
          section: s,
          now: now,
          collapsed: isCollapsed,
          onToggle: group == null ? null : toggle,
          onOpen: onOpen,
        );
      },
    );
  }
}

/// Hides [child] with a short size animation when [collapsed].
class _Collapsible extends StatelessWidget {
  const _Collapsible({required this.collapsed, required this.child});

  final bool collapsed;
  final Widget child;

  @override
  Widget build(BuildContext context) => ClipRect(
    child: AnimatedSize(
      duration: const Duration(milliseconds: 220),
      curve: const Cubic(0.22, 1, 0.36, 1),
      alignment: Alignment.topCenter,
      child: collapsed ? const SizedBox(width: double.infinity) : child,
    ),
  );
}

/// Chevron that points down when open and right when collapsed.
class _Chevron extends StatelessWidget {
  const _Chevron({required this.collapsed});

  final bool collapsed;

  @override
  Widget build(BuildContext context) => AnimatedRotation(
    turns: collapsed ? -0.25 : 0,
    duration: const Duration(milliseconds: 180),
    curve: const Cubic(0.22, 1, 0.36, 1),
    child: Glyph(
      GlyphKind.chevronDown,
      size: 16,
      color: InspectorPalette.of(context).textMuted,
    ),
  );
}

/// Makes a visit header a toggle for its calls, for taps and screen
/// readers.
Widget _visitToggle({
  required VisitGroup group,
  required bool collapsed,
  required VoidCallback onToggle,
  required Widget child,
}) => Semantics(
  key: ValueKey('inspector-visit-${_CallList.keyOf(group)}'),
  button: true,
  expanded: !collapsed,
  label: '${collapsed ? 'Expand' : 'Collapse'} ${group.screen ?? 'No screen'}',
  child: InkWell(onTap: onToggle, child: child),
);

/// Visit meta: `HH:mm:ss · 3 calls · 1 failed · 840 ms`.
Widget _visitMeta(BuildContext context, VisitGroup group, DateTime now) {
  final p = InspectorPalette.of(context);
  final meta = inspectorMono(context, color: p.textMuted);
  final n = group.calls.length;
  final failed = group.failed;
  final span = group.end(now).difference(group.start);
  return Text.rich(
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
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
  );
}

/// Section header of the dense list.
class _VisitHeader extends StatelessWidget {
  const _VisitHeader({
    required this.group,
    required this.now,
    required this.collapsed,
    required this.onToggle,
  });

  final VisitGroup group;
  final DateTime now;
  final bool collapsed;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final p = InspectorPalette.of(context);
    return _visitToggle(
      group: group,
      collapsed: collapsed,
      onToggle: onToggle,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 14, 16, 8),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: p.hairline)),
        ),
        child: Row(
          children: [
            _Chevron(collapsed: collapsed),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                group.screen ?? 'No screen',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Align(
                alignment: Alignment.centerRight,
                child: _visitMeta(context, group, now),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A call as one dense table-like row: type, status, name, HTTP status,
/// duration and a mini waterfall.
class _DenseRow extends StatelessWidget {
  const _DenseRow({
    required this.placed,
    required this.selected,
    required this.onTap,
  });

  final _Placed placed;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = InspectorPalette.of(context);
    final call = placed.call;
    final failed = isFailure(call.status);
    final pending = call.status == InspectedStatus.pending;
    return Material(
      color: selected ? p.raised : Colors.transparent,
      child: InkWell(
        key: ValueKey('inspector-call-${call.id}'),
        onTap: onTap,
        child: Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: p.hairline)),
          ),
          child: Row(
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
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                    color: failed ? p.negative : p.text,
                  ),
                ),
              ),
              SizedBox(
                width: 36,
                child: Text(
                  call.httpStatus?.toString() ?? '',
                  textAlign: TextAlign.right,
                  style: inspectorMono(
                    context,
                    color: failed ? p.negative : p.textMuted,
                  ),
                ),
              ),
              SizedBox(
                width: 68,
                child: Text(
                  pending ? 'Pending' : formatDuration(call.duration),
                  textAlign: TextAlign.right,
                  style: inspectorMono(
                    context,
                    color: pending ? p.accent : p.textSecondary,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 72,
                child: TimingBar(
                  start: placed.start,
                  width: placed.width,
                  color: selected ? p.accent : barColor(p, call.status),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A screen visit as a card with its calls, for phones.
class _VisitCard extends StatelessWidget {
  const _VisitCard({
    required this.section,
    required this.now,
    required this.collapsed,
    required this.onToggle,
    required this.onOpen,
  });

  final _Section section;
  final DateTime now;
  final bool collapsed;

  /// `null` for the untracked group, which has no header.
  final VoidCallback? onToggle;

  final ValueChanged<InspectedCall> onOpen;

  @override
  Widget build(BuildContext context) {
    final p = InspectorPalette.of(context);
    final group = section.group;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Container(
        decoration: BoxDecoration(
          color: p.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: p.hairline),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (group != null && onToggle != null)
              _visitToggle(
                group: group,
                collapsed: collapsed,
                onToggle: onToggle!,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(12, 12, 12, collapsed ? 12 : 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              group.screen ?? 'No screen',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                            const SizedBox(height: 2),
                            _visitMeta(context, group, now),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      _Chevron(collapsed: collapsed),
                    ],
                  ),
                ),
              ),
            _Collapsible(
              collapsed: collapsed,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final placed in section.calls)
                    _CardRow(placed: placed, onTap: () => onOpen(placed.call)),
                  const SizedBox(height: 4),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CardRow extends StatelessWidget {
  const _CardRow({required this.placed, required this.onTap});

  final _Placed placed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = InspectorPalette.of(context);
    final call = placed.call;
    final failed = isFailure(call.status);
    final pending = call.status == InspectedStatus.pending;
    return InkWell(
      key: ValueKey('inspector-call-${call.id}'),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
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
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w500,
                      color: failed ? p.negative : p.text,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  pending ? 'Pending' : formatDuration(call.duration),
                  style: inspectorMono(
                    context,
                    color: pending ? p.accent : p.textSecondary,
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
                      start: placed.start,
                      width: placed.width,
                      color: barColor(p, call.status),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    call.httpStatus != null
                        ? 'HTTP ${call.httpStatus}'
                        : statusLabel(call.status),
                    style: inspectorMono(
                      context,
                      color: failed ? p.negative : p.textMuted,
                    ),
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
