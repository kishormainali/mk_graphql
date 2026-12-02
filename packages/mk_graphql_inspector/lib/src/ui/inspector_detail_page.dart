// The Flutter SDK still ships Material; the replacement package is not an SDK
// dependency, so the deprecation is acknowledged here.
// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gql/ast.dart' show OperationType;

import '../export/call_export.dart';
import '../mk_graphql_inspector.dart';
import '../model/inspected_call.dart';
import 'inspector_scope.dart';
import 'ui_helpers.dart';

/// Shows one [InspectedCall] in Overview / Request / Response tabs.
///
/// Updates live while the call is pending. Keeps showing the last known data
/// when the call is cleared or evicted from the store.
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

  Future<void> _copy(BuildContext context, String text, String label) async {
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: text));
    if (!context.mounted) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('Copied $label')));
  }

  @override
  Widget build(BuildContext context) {
    return InspectorScope(
      child: ScaffoldMessenger(child: Builder(builder: _buildPage)),
    );
  }

  Widget _buildPage(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: Text(call.operationName, overflow: TextOverflow.ellipsis),
          actions: [
            IconButton(
              tooltip: 'Copy cURL',
              icon: const Icon(Icons.terminal),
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
            IconButton(
              tooltip: 'Copy JSON',
              icon: const Icon(Icons.data_object),
              onPressed: () => _copy(context, toJson(call), 'JSON'),
            ),
          ],
          bottom: const TabBar(
            tabs: [
              Tab(text: 'Overview'),
              Tab(text: 'Request'),
              Tab(text: 'Response'),
            ],
          ),
        ),
        body: ListenableBuilder(
          listenable: inspector.store,
          builder: (context, _) => TabBarView(
            children: [
              _Overview(inspector: inspector, call: call),
              _Request(call: call),
              _Response(call: call),
            ],
          ),
        ),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.title, this.child);

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 4),
          child,
        ],
      ),
    );
  }
}

Widget _page(List<Widget> children) => SingleChildScrollView(
  padding: const EdgeInsets.all(16),
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: children,
  ),
);

class _Overview extends StatelessWidget {
  const _Overview({required this.inspector, required this.call});

  final MkGraphQLInspector inspector;
  final InspectedCall call;

  Widget _row(BuildContext context, String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 104,
          child: Text(label, style: Theme.of(context).textTheme.labelLarge),
        ),
        Expanded(child: SelectableText(value)),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final endpoint = inspector.redaction.text(
      inspector.endpoint ?? kPlaceholderEndpoint,
      maxLength: null,
    );
    return _page([
      _row(context, 'Operation', call.operationName),
      _row(context, 'Type', call.operationType.name),
      _row(context, 'Status', statusLabel(call.status)),
      _row(context, 'Duration', formatDuration(call.duration)),
      _row(
        context,
        'HTTP status',
        call.httpStatus?.toString() ?? kNotAvailable,
      ),
      _row(context, 'Started at', formatTime(call.startedAt)),
      _row(context, 'Endpoint', endpoint),
      _row(context, 'Call id', '${call.id}'),
      _row(context, 'Transport error', call.transportError ?? kNotAvailable),
    ]);
  }
}

class _Request extends StatelessWidget {
  const _Request({required this.call});

  final InspectedCall call;

  @override
  Widget build(BuildContext context) {
    return _page([
      _Section('Document', CodeText(call.document)),
      _Section(
        'Variables',
        call.variables.isEmpty
            ? const Text(kNotAvailable)
            : CodeText(prettyJson(call.variables)),
      ),
      _Section(
        'Headers',
        call.requestHeaders.isEmpty
            ? const Text(kNotAvailable)
            : SelectableText(
                call.requestHeaders.entries
                    .map((e) => '${e.key}: ${e.value}')
                    .join('\n'),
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
    final isSub = call.events.isNotEmpty;
    return _page([
      _Section(
        'Data',
        call.responseData == null
            ? const Text(kNotAvailable)
            : CodeText(prettyJson(call.responseData)),
      ),
      _Section(
        'GraphQL errors',
        call.errors.isEmpty
            ? const Text('none')
            : CodeText(prettyJson(call.errors)),
      ),
      if (isSub || call.operationType == OperationType.subscription)
        _Section(
          'Events (${call.events.length})',
          call.events.isEmpty
              ? const Text('none')
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final e in call.events)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              formatTime(e.at),
                              style: Theme.of(context).textTheme.labelMedium,
                            ),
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
                  ],
                ),
        ),
    ]);
  }
}
