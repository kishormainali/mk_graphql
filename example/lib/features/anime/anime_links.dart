import 'package:auto_route/auto_route.dart';
import 'package:material_ui/material_ui.dart';

import '../../graphql/generated/anime.gql.dart';
import '../../router/app_router.gr.dart';
import 'hidden_genres.dart';

/// Related anime, characters and recommendations. The anime link back to each
/// other, so the cached data loops; every screen still opens from the cache.
class AnimeLinks extends StatelessWidget {
  final GetAnimeDetailsMediaModel media;

  const AnimeLinks({super.key, required this.media});

  @override
  Widget build(BuildContext context) {
    _Link? anime(LinkedAnimeFragment? node, String? caption) {
      if (node == null ||
          node.type != MediaType.anime ||
          node.isAdult == true ||
          (node.genres ?? const []).any(hiddenGenres.contains)) {
        return null;
      }
      return (
        title: node.title?.english ?? node.title?.romaji ?? 'Unknown',
        caption: caption,
        image: node.coverImage?.large,
        onTap: () => context.router.push(AnimeDetailsRoute(id: node.id)),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _LinkRow('Related anime', [
          for (final edge in media.relations?.edges ?? const [])
            ?anime(edge?.node, _words(edge?.relationType)),
        ]),
        _LinkRow('Characters', [
          for (final edge in media.characters?.edges ?? const [])
            if (edge?.node case final character?)
              (
                title: character.name?.full ?? 'Unknown',
                caption: _words(edge?.role),
                image: character.image?.large,
                onTap: null,
              ),
        ]),
        _LinkRow('Recommendations', [
          for (final node in media.recommendations?.nodes ?? const [])
            ?anime(node?.mediaRecommendation, null),
        ]),
      ],
    );
  }
}

typedef _Link = ({
  String title,
  String? caption,
  String? image,
  VoidCallback? onTap,
});

/// `sideStory` as "Side story".
String? _words(Enum? value) {
  if (value == null) return null;
  final words = value.name.replaceAllMapped(
    RegExp('[A-Z]'),
    (m) => ' ${m[0]!.toLowerCase()}',
  );
  return words[0].toUpperCase() + words.substring(1);
}

class _LinkRow extends StatelessWidget {
  final String title;
  final List<_Link> links;

  const _LinkRow(this.title, this.links);

  @override
  Widget build(BuildContext context) {
    if (links.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 16,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          // The cover, then three lines of text at the user's text size.
          height: 156 + MediaQuery.textScalerOf(context).scale(56),
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: links.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (_, index) => _LinkCard(links[index]),
          ),
        ),
        const SizedBox(height: 20),
      ],
    );
  }
}

class _LinkCard extends StatelessWidget {
  final _Link link;

  const _LinkCard(this.link);

  @override
  Widget build(BuildContext context) {
    final caption = link.caption;
    return InkWell(
      onTap: link.onTap,
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        width: 100,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: SizedBox(
                width: 100,
                height: 150,
                child: CoverImage(link.image),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              link.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 12),
            ),
            if (caption != null)
              Text(
                caption,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: Colors.grey.shade400, fontSize: 11),
              ),
          ],
        ),
      ),
    );
  }
}

/// An image that turns into a placeholder when it's missing or can't be
/// loaded, for example offline: the GraphQL cache keeps the address only.
class CoverImage extends StatelessWidget {
  final String? url;

  const CoverImage(this.url, {super.key});

  @override
  Widget build(BuildContext context) {
    const placeholder = ColoredBox(
      color: Color(0xFF334155),
      child: Center(child: Icon(Icons.movie_rounded, color: Colors.grey)),
    );
    final url = this.url;
    if (url == null) return placeholder;
    return Image.network(
      url,
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => placeholder,
    );
  }
}
