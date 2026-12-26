# Example app: improve AniList Explorer

Approved 2026-12-26. Only `example/` changes; the published packages don't.

## Why

The example is the first thing a developer tries. It works, but every icon is an empty box, it
offers adult genres, it looks wrong on a wide screen, and it shows neither linked entities nor
offline reading, which the cache does well.

## Approaches

- **A new app with its own small server**: could show edits, live updates, login and uploads. More
  work, and people have to start a server.
- **Improve the AniList app** (chosen): real data, no setup. AniList only allows changes with each
  developer's own account, so those features stay out.

## What changes

1. **Icons**: `uses-material-design: true`.
2. **Adult content**: the list query excludes it on the server; the genre chips, related anime and
  recommendations leave it out in the app.
3. **Grid**: the number of columns follows the width. The next page loads when the end of the list
  is built, not on scroll: on a wide screen one page may not fill the window.
4. **Refresh** keeps the search, genre and sort. A failed refresh keeps what is on screen.
5. **Errors** say "You're offline." or "AniList isn't responding.", with a retry button.
6. **Details page**: related anime, characters and recommendations, each anime tappable.
7. **Offline**: a page opened before opens without a connection, with a "Saved copy" note. The list
  shows its saved copy first and then refreshes itself.
8. **"How it works"** replaces "Client Optimizations", its demos grouped under headings.
9. **README**: screenshots, a feature-to-file table, and what the app doesn't show.

## Decisions

- Loads on the list run one after another: `GraphQLPaginator` shows whichever reply lands last, so
  an older search could replace a newer one. That belongs in core; it isn't fixed here.
- `defaultCacheTime` goes from 2 minutes to 7 days. It only counts for watched queries, and only
  while the app runs. Everything else stays on disk until "Clear saved data".
- "Offline" means the connection failed. The app can't tell a dead network from an unreachable
  AniList.
- Cover images aren't saved by the GraphQL cache; offline they show a placeholder unless the
  platform still has them.

## Checks

Tests for: refresh keeps filters, hidden genres, one load at a time, details online, offline with
and without a saved copy, failed refresh, columns. Then the running app in a browser at phone and
desktop width.
