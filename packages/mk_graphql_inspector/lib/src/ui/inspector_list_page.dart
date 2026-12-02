// The Flutter SDK still ships Material; the replacement package is not an SDK
// dependency, so the deprecation is acknowledged here.
// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:gql/ast.dart' show OperationType;

import '../mk_graphql_inspector.dart';
import '../model/inspected_call.dart';
import 'inspector_detail_page.dart';
import 'inspector_scope.dart';
import 'ui_helpers.dart';

enum _StatusFilter { ok, error, pending }

bool _matchesStatus(_StatusFilter f, InspectedStatus s) => switch (f) {
  _StatusFilter.ok => s == InspectedStatus.ok,
  _StatusFilter.error =>
    s == InspectedStatus.graphqlError || s == InspectedStatus.transportError,
  _StatusFilter.pending => s == InspectedStatus.pending,
};

/// Lists the calls recorded by an inspector, newest first, with search and
/// filters. Tapping a row opens an [InspectorDetailPage].
class InspectorListPage extends StatefulWidget {
  /// Creates the list page for [inspector].
  const InspectorListPage({super.key, required this.inspector});

  /// The inspector whose calls are shown.
  final MkGraphQLInspector inspector;

  @override
  State<InspectorListPage> createState() => _InspectorListPageState();
}

class _InspectorListPageState extends State<InspectorListPage> {
  String _query = '';
  final Set<OperationType> _types = <OperationType>{};
  final Set<_StatusFilter> _statuses = <_StatusFilter>{};

  bool _matches(InspectedCall c) {
    if (_query.isNotEmpty &&
        !c.operationName.toLowerCase().contains(_query.toLowerCase())) {
      return false;
    }
    if (_types.isNotEmpty && !_types.contains(c.operationType)) return false;
    if (_statuses.isNotEmpty &&
        !_statuses.any((f) => _matchesStatus(f, c.status))) {
      return false;
    }
    return true;
  }

  void _toggle<T>(Set<T> set, T v, bool on) =>
      setState(() => on ? set.add(v) : set.remove(v));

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
          final calls = all.where(_matches).toList();
          return Scaffold(
            appBar: AppBar(
              title: const Text('Inspector'),
              actions: [
                IconButton(
                  tooltip: 'Clear',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: inspector.store.clear,
                ),
              ],
            ),
            body: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                  child: TextField(
                    key: const Key('inspector-search'),
                    decoration: const InputDecoration(
                      hintText: 'Search by operation name',
                      prefixIcon: Icon(Icons.search),
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (v) => setState(() => _query = v.trim()),
                  ),
                ),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      for (final t in OperationType.values)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: FilterChip(
                            label: Text(t.name),
                            selected: _types.contains(t),
                            onSelected: (on) => _toggle(_types, t, on),
                          ),
                        ),
                      for (final s in _StatusFilter.values)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: FilterChip(
                            label: Text(s.name),
                            selected: _statuses.contains(s),
                            onSelected: (on) => _toggle(_statuses, s, on),
                          ),
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: calls.isEmpty
                      ? Center(
                          child: Text(
                            enabled
                                ? 'No requests recorded'
                                : 'Inspector is disabled',
                          ),
                        )
                      : ListView.builder(
                          itemCount: calls.length,
                          itemBuilder: (context, i) =>
                              _CallTile(inspector: inspector, call: calls[i]),
                        ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _CallTile extends StatelessWidget {
  const _CallTile({required this.inspector, required this.call});

  final MkGraphQLInspector inspector;
  final InspectedCall call;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = statusColor(call.status, scheme);
    final parts = <String>[
      call.operationType.name,
      statusLabel(call.status),
      formatDuration(call.duration),
      if (call.httpStatus != null) 'HTTP ${call.httpStatus}',
      formatTime(call.startedAt),
    ];
    return ListTile(
      key: ValueKey('inspector-call-${call.id}'),
      leading: Icon(statusIcon(call.status), color: color),
      title: Text(
        call.operationName,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(parts.join(' · '), maxLines: 2),
      onTap: () => Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => InspectorDetailPage(inspector: inspector, call: call),
        ),
      ),
    );
  }
}
