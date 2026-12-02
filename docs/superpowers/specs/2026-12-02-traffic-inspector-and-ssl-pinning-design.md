# Traffic Inspector, Interceptor Hook & SSL Pinning — Design

Status: draft, awaiting user approval (2026-12-02).

## Intent and why

The maintainer wants an Alice/Chucker-style traffic inspector for `mk_graphql`
clients that (1) can be switched on/off **at runtime** from a feature-flag system
and so can be enabled for specific users only, and (2) a client option to
enable/disable **SSL pinning**.

Today `GraphQLClient(dio: ...)` already lets Dio interceptors see HTTP, SSE and
refresh traffic, but: WebSocket subscriptions bypass Dio, Dio sees raw HTTP rather
than GraphQL operations, and the link pipeline
(`Auth → Typename → Logger → transport`) can't be extended. So the work is a
pipeline hook, a pinning option, and a separate inspector package built on the hook.

## Goals

- `mk_graphql` (minor release): a public way to insert custom `Link`s into the
  pipeline; an SSL-pinning option with a runtime on/off switch.
- New package `mk_graphql_inspector`: records GraphQL traffic, in-app UI to browse it,
  runtime on/off driven by the host app's feature flags.
- Zero meaningful cost and zero retained data while the inspector is off.

## Non-goals

- No dependency on any feature-flag vendor; no shake detector or local notifications in v1
  (entry points are an overlay button and an explicit `open(context)` call).
- No raw-HTTP/REST capture of non-GraphQL Dio calls in v1 (a Dio interceptor adapter
  may follow).
- Cache hits are not recorded: they are served above the link pipeline, so a link
  never sees them. (Correction to an earlier remark in conversation.)
- No persistence to disk, no HAR export in v1.
- Not a MITM proxy; no traffic modification/mocking.

## Anti-goals (failure even if it "works")

- Secrets (`Authorization`, tokens, passwords) visible in the inspector UI by default.
- Any observable behavior/perf change for apps that don't use the inspector.
- Pinning that silently does nothing when enabled (must fail loudly on unsupported
  setups — see below).

## Approaches considered (user chose A)

- **A. Separate package `mk_graphql_inspector` (chosen).** Core gets only the hook,
  pinning and switch; recorder and UI live in the new package. Apps not using it ship
  no UI; independent release cadence. Cost: a second package, CI and publish workflow.
- B. Inside `mk_graphql`: simpler adoption, but UI ships to everyone and couples releases.
- C. Core only, events stream, no UI: smallest, but doesn't deliver an Alice/Chucker-style tool.

## Design

### 1. `mk_graphql` — interceptor hook

New constructor parameter on `GraphQLClient` / `GraphQLClient.create` / `fromLink`
passthrough: `List<Link> interceptors = const []`. They are inserted after
`TypenameLink` and before `LoggerLink`, in list order (same reasoning as LoggerLink's
placement: they see the final document and final headers, including auth-refresh
retries). Exported docs update `docs/mk_graphql/links.md` ("Customizing beyond the
constructor" section is currently wrong once this lands).

### 2. `mk_graphql` — SSL pinning

```dart
GraphQLClient(
  url: ...,
  sslPinning: SslPinning(
    sha256Fingerprints: {'AB:CD:...'},      // SHA-256 of the DER certificate
    enabled: () => flags.sslPinningOn,       // evaluated per new TLS handshake
    allowedHosts: {'api.example.com'},       // optional; default = host of `url`/`wsUrl`/`sseUrl`
  ),
)
```

- Implemented as a handshake-time check (Ruling 2026-12-02: Dio's `validateCertificate` only
  runs after the request has been sent, which would leak `Authorization` to a rogue-CA attacker).
  `applyTo(Dio)` wraps the Dio's `IOHttpClientAdapter` in a `PinnedHttpClientAdapter` that, per request,
  routes pinned hosts (when `enabled()`) through an `HttpClient` with an untrusted-roots
  `SecurityContext` whose `badCertificateCallback` accepts only the pinned leaf fingerprint, and
  everything else through the original adapter. Pinned hosts therefore trust exactly the pin
  (no chain/expiry check); unpinned hosts or `enabled() == false` keep normal trust. Hosts not in
  `allowedHosts` are not pinned.
- If the caller supplied a Dio whose adapter isn't an `IOHttpClientAdapter`
  (or the platform is web) and pinning is configured, construction throws
  `StateError`/asserts rather than silently not pinning. Also exposed as
  `SslPinning.applyTo(Dio)` for apps that wire their own Dio.
- The toggle is evaluated per request (routing), so it takes effect immediately for pinning; pooled
  connections already established stay open. `GraphQLClient.resetConnections()` (closes the adapter with
  `force: true`) lets an app apply a flag change immediately.
- Empty fingerprint set with pinning enabled throws (would reject everything).
- **WebSocket caveat (builder to verify, user to confirm):** `WebSocketLink` doesn't go
  through Dio, and `HttpClient.badCertificateCallback` only fires for already-invalid
  certs, so fingerprint pinning for WS is not straightforward. v1 plan: document that
  WebSocket is *not* covered unless feasible via a `SecurityContext`/custom-client
  approach the builder can prove with a test; do not claim coverage otherwise.
  `sslPinning` doc comment must state this plainly.

### 2b. `mk_graphql` — debug proxy (HTTP Toolkit / Charles / mitmproxy)

```dart
GraphQLClient(
  url: ...,
  debugProxy: DebugProxy(
    host: '192.168.1.20',          // dev machine; Android emulator uses 10.0.2.2
    port: 8000,                    // HTTP Toolkit default
    enabled: () => flags.debugProxyOn,   // evaluated per new connection
  ),
)
```

- Dart ignores the system proxy, so this sets `findProxy` on the client's
  `IOHttpClientAdapter` (`PROXY host:port` when `enabled()`, else `DIRECT`). Covers HTTP,
  SSE and token-refresh traffic. Same adapter rules as pinning: non-IO adapter/web throws
  when configured; also `DebugProxy.applyTo(Dio)`.
- Takes effect on new connections; `resetConnections()` applies a change immediately.
- The proxy re-signs TLS, so the device must trust the tool's CA (user's setup) and SSL
  pinning must be off while the proxy is on. Constructing a client with both enabled at
  runtime is allowed, but the docs state the conflict and show sharing one flag.
- Must be unusable in release builds: the `enabled()` default is `() => kDebugMode`-gated —
  `DebugProxy` ignores `enabled()` and stays `DIRECT` when `kReleaseMode`, unless
  `allowInRelease: true` is passed explicitly.
- WebSocket proxying is best effort via a custom `HttpClient`; same verify-or-document
  rule as WebSocket pinning.
- Out of scope: pushing recorded inspector calls to external receivers (no sink in v1).

### 3. `mk_graphql_inspector` (new package under `packages/`)

Dependencies: `mk_graphql`, `flutter`. Added to the root workspace `pubspec.yaml`.

**Core pieces**
- `InspectorStore` — ring buffer (default 500 entries) of `InspectedCall`
  (id, operation name/type, document, variables, request headers, status/HTTP code,
  response data, GraphQL errors, transport error, start time, duration, subscription
  events as a capped list). `ChangeNotifier`.
- `InspectorLink extends Link` — records into the store; always installed, so it can be
  toggled at runtime. Fast path when disabled: forward the request untouched, no
  allocation, no stream wrapping.
- `MkGraphQLInspector` — facade:
  ```dart
  final inspector = MkGraphQLInspector(
    enabled: flagNotifier,            // ValueListenable<bool> — the feature flag
    redaction: InspectorRedaction(),  // defaults on; header/key deny-list
    maxEntries: 500,
  );
  GraphQLClient(url: ..., interceptors: [inspector.link], ...);
  ```
- Runtime behavior: when `enabled` flips true → start recording; flips false → stop
  recording, **clear the store** (default; `clearOnDisable: false` to keep) and hide
  entry points. Per-user targeting is entirely the host app's flag system
  (docs include a Remote Config / LaunchDarkly-style example feeding a `ValueNotifier`).
  Default when no flag is provided: disabled (opt-in, never on by accident).
- Redaction: reuse the same sensitive-key idea as `Logger` (password, token, authorization,
  etc.), applied at **capture time** so raw secrets are never held in the store;
  header deny-list covers `Authorization`, `Cookie`, `Set-Cookie`. Configurable.
  Do not depend on `Logger`'s private list — extract or duplicate with a shared public
  constant in core if the builder prefers (small core change allowed).

**UI**
- `InspectorOverlay` widget (wraps app `builder:`): floating draggable button with call
  count badge, rendered only while enabled.
- `MkGraphQLInspector.open(BuildContext)` pushes the inspector screen.
- List screen: newest first, status chip (ok / GraphQL error / transport error / pending),
  operation type, duration, search by operation name, filter by type/status, clear button.
- Detail screen tabs: Overview (timing, endpoint, status), Request (document, variables,
  headers), Response (data, errors), and for subscriptions an event log.
  Actions: copy cURL, copy request/response JSON.
- Theming follows the host `Theme`; no extra UI dependencies.

**Data available to the link:** whatever the core transport contexts expose
(`HttpLinkHeaders`, `HttpLinkResponseContext`, DioLink exceptions). Fields the
transport doesn't surface (e.g., response headers for some links) are shown as
"not available", not guessed.

### 4. Repo, release, docs

- New `packages/mk_graphql_inspector` with its own `ci-` and `publish-` workflows
  copied from the existing per-package ones; root `pubspec.yaml` workspace entry;
  root README package table.
- `mk_graphql` → 1.7.0 (CHANGELOG: `interceptors`, `sslPinning`, `resetConnections`);
  `mk_graphql_inspector` → 0.1.0.
- Docs: `docs/mk_graphql/links.md` (interceptors), new `docs/mk_graphql/ssl-pinning.md`,
  new `docs/mk_graphql_inspector/` (getting started, feature flags, redaction).
- Example app: wire the inspector behind a toggle on the existing Optimizations page.

### 5. Testing

- Core: pipeline order with `interceptors`; pinning accept/reject/disabled/allowedHosts via
  an in-process TLS server with a self-signed cert; fail-loud cases (non-IO adapter, empty set);
  `enabled()` flipping between requests; `resetConnections`.
- Inspector: store ring-buffer cap; link records success/GraphQL error/transport error/
  subscription events; disabled fast path leaves store empty and requests untouched;
  flag flip on/off clears store; redaction of headers and variables; widget tests for list
  filtering, detail tabs and overlay visibility following the flag.

## Left to the builder

Fingerprint format/normalization (colons/case), exact ring-buffer and subscription-event
caps, widget layout details, whether to expose a shared redaction constant from core,
and the WebSocket pinning feasibility call above.

## Calls I made (for the maintainer to check)

1. One `interceptors: List<Link>` parameter, placed between `TypenameLink` and `LoggerLink`.
2. Pinning by DER-certificate SHA-256 fingerprint, with a per-handshake `enabled()` callback.
3. WebSocket pinning not promised in v1.
4. Inspector off by default; store cleared when flag turns off.
5. Overlay button + `open(context)` only; no shake or notifications in v1.
6. Memory-only, 500-entry cap, redaction at capture time.
7. Version bumps: core 1.7.0, inspector 0.1.0.
