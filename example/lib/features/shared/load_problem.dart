import 'package:material_ui/material_ui.dart';
import 'package:mk_graphql/mk_graphql.dart';

/// What to tell the user about a failed request.
String problemText(Object? error) {
  if (error is NetworkException) return "You're offline.";
  if (error is NotFoundException) return "AniList doesn't have this anime.";
  return "AniList isn't responding.";
}

/// Shown instead of a page that has nothing to show.
class LoadFailed extends StatelessWidget {
  final String problem;
  final VoidCallback onRetry;

  const LoadFailed({super.key, required this.problem, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_rounded, color: Colors.grey, size: 48),
            const SizedBox(height: 12),
            Text(
              problem,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white70, fontSize: 16),
            ),
            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Try again'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Shown above data from the cache that couldn't be refreshed.
class SavedCopyNote extends StatelessWidget {
  final String problem;
  final VoidCallback onRetry;

  const SavedCopyNote({
    super.key,
    required this.problem,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      padding: const EdgeInsets.only(left: 12),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          const Icon(Icons.cloud_off_rounded, color: Colors.amber, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Saved copy. $problem',
              style: const TextStyle(color: Colors.white70, fontSize: 13),
            ),
          ),
          TextButton(onPressed: onRetry, child: const Text('Try again')),
        ],
      ),
    );
  }
}
