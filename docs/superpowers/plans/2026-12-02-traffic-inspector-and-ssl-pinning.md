# Traffic Inspector, Interceptor Hook, SSL Pinning & Debug Proxy Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a link-interceptor hook, runtime-switchable SSL pinning and a debug proxy to `mk_graphql`, and a new `mk_graphql_inspector` package (Alice/Chucker-style traffic inspector) switched on/off at runtime by a feature flag.

**Architecture:** Core gains `interceptors: List<Link>` (inserted between `TypenameLink` and `LoggerLink`), plus `SslPinning` and `DebugProxy` configs that hook the client's `IOHttpClientAdapter` and evaluate an `enabled()` callback per new connection. The inspector package supplies an always-installed `InspectorLink` that records into a capped in-memory `InspectorStore` only while its flag is on, plus a Flutter UI.

**Tech Stack:** Dart/Flutter, `gql_link`/`gql_exec`, Dio 5 (`IOHttpClientAdapter`), `crypto` (new core dep), `flutter_test`.

**Spec:** `docs/superpowers/specs/2026-12-02-traffic-inspector-and-ssl-pinning-design.md`

## Global Constraints

- Core `mk_graphql` → version `1.7.0`; `mk_graphql_inspector` → `0.1.0` (inspector depends on `mk_graphql: ^1.7.0`, `resolution: workspace`).
- SDK `'>=3.11.0 <4.0.0'`, Flutter `'>=3.47.0'` (same as core).
- Pinning: SHA-256 of the DER certificate; `enabled()` evaluated per new TLS handshake; pinning is checked during the TLS handshake (never after request bytes are sent); pinned hosts trust exactly the pinned leaf fingerprint, other hosts keep normal trust; empty fingerprint set or unsupported adapter/platform **throws**, never silently no-ops.
- Debug proxy: ignores `enabled()` and stays `DIRECT` when `kReleaseMode` unless `allowInRelease: true`.
- Inspector: off by default; memory only; default cap 500 entries; redaction at capture time (never store raw secrets); `Authorization`, `Cookie`, `Set-Cookie` headers redacted by default; store cleared when the flag turns off (`clearOnDisable: true` default).
- The inspector must never change or break traffic: any internal failure is swallowed, the request/response passes through untouched.
- Cache hits are not recorded (served above the link pipeline). No shake/notifications/HAR/disk persistence/sink in v1.
- Commands run from the package dir with `flutter test`; CI also runs `dart format --set-exit-if-changed .` and `flutter analyze`.

## Review Focus

1. Variables containing non-JSON-encodable values (Dio `MultipartFile` uploads): capture must not throw and the upload must still be sent.
2. Flag flips off while a call is in flight: that call completes for the caller but must not write into the cleared store.
3. A subscription that streams forever: per-call event list stays capped; memory bounded.
4. Fingerprint input formats (`AB:CD…`, lowercase, no separators, surrounding whitespace) and hosts not in `allowedHosts` / IP-literal hosts.
5. Pinning and debug proxy both enabled at once: documented conflict, no crash, pinned handshake rejection surfaces as `DioLinkCertificateException`.

---

### Task 1: `interceptors` parameter on `GraphQLClient`

**Files:**
- Modify: `packages/mk_graphql/lib/src/client/client.dart` (factory ~171, `create` ~352, `_buildPipeline` ~610)
- Test: `packages/mk_graphql/test/interceptors_test.dart`

**Interfaces:**
- Produces: `GraphQLClient({..., List<Link> interceptors = const []})` and the same on `GraphQLClient.create`; `_buildPipeline(..., List<Link> interceptors = const [])`.

- [ ] **Step 1: Write failing tests** in `interceptors_test.dart` using a Dio with a stub `HttpClientAdapter` returning `{"data":{}}`:
  - `interceptors run after TypenameLink` — a recording `Link` sees `__typename` in the printed document.
  - `interceptors run in list order` — two links append `'a'`/`'b'` to a list; expect `['a','b']`.
  - `interceptors run before the transport` — a link that short-circuits with a canned `Response` means the stub adapter is never called.
- [ ] **Step 2: Run** `flutter test test/interceptors_test.dart` → FAIL (`interceptors` undefined).
- [ ] **Step 3: Implement** the parameter on both factories and insert `...interceptors` into `links` after the `TypenameLink` block and before `LoggerLink` in `_buildPipeline`. Doc comment states placement and why.
- [ ] **Step 4: Run** the test and `flutter test` (full suite) → PASS.
- [ ] **Step 5: Commit** `feat(client): add interceptors hook to the link pipeline`.

### Task 2: `SslPinning`

**Files:**
- Create: `packages/mk_graphql/lib/src/security/ssl_pinning.dart`
- Modify: `packages/mk_graphql/pubspec.yaml` (add `crypto`), `packages/mk_graphql/lib/mk_graphql.dart` (export)
- Test: `packages/mk_graphql/test/ssl_pinning_test.dart`

**Interfaces:**
- Produces:
  ```dart
  class SslPinning {
    SslPinning({required Set<String> sha256Fingerprints,
                bool Function()? enabled, Set<String>? allowedHosts});
    bool get isEnabled;                                   // enabled?.call() ?? true
    bool accepts({required List<int> derCertificate, required String host});
    void applyTo(Dio dio);   // replaces dio.httpClientAdapter with a PinnedHttpClientAdapter wrapping the existing IOHttpClientAdapter; throws StateError if it isn't one; idempotent (never double-wraps)
    HttpClient createPinnedHttpClient();   // HttpClient(context: SecurityContext(withTrustedRoots: false)) whose badCertificateCallback accepts only when accepts(der, host) — handshake-time check, before any request bytes
  }
  /// Per request: pinned adapter when isEnabled && host pinned, else the original adapter.
  class PinnedHttpClientAdapter implements HttpClientAdapter { ... }   // @internal fields expose the two inner IOHttpClientAdapters
  ```
  **Ruling (replaces `validateCertificate`):** Dio's `validateCertificate` runs only after the request (headers + body) has been sent, so a rogue-CA attacker would receive `Authorization` before rejection. Pinning must reject during the TLS handshake. Pinned hosts therefore trust exactly the pinned leaf fingerprint (all-roots-untrusted context + `badCertificateCallback`); unpinned hosts or `enabled() == false` use the original adapter with normal trust. Runtime switching is per request, no reset needed.
  `allowedHosts == null` means "pin every host" at this layer (the client narrows it to the configured URLs' hosts in Task 4).

- [ ] **Step 1: Write failing tests**:
  - `accepts matching fingerprint` / `rejects different fingerprint` with synthetic DER bytes.
  - `fingerprint formats normalize` — `'AB:CD:..'`, uppercase, lowercase no-colon, padded whitespace all equal.
  - `disabled accepts anything`; `enabled() is re-read on every call` (flip a variable between two `accepts` calls).
  - `host outside allowedHosts is not pinned`.
  - `empty fingerprint set throws ArgumentError` at construction.
  - `applyTo throws StateError for a non-IO adapter`.
  - Integration (`HttpServer.bindSecure` with a self-signed test cert checked into `test/fixtures/`): pinned Dio completes with the right fingerprint; wrong fingerprint throws `DioException` of type `badCertificate`; `enabled: () => false` completes against the same wrong fingerprint.
- [ ] **Step 2: Run** → FAIL.
- [ ] **Step 3: Implement** with `crypto` `sha256`; normalize by stripping `:`/whitespace and lowercasing; `applyTo` installs the `PinnedHttpClientAdapter` (see ruling above); `close(force)` closes both inner adapters. Extra test required: a pinned request to a server with a **wrong** cert must fail **before the server receives any request** (assert the server handler never ran) — this is the behavior the previous `validateCertificate` approach failed.
- [ ] **Step 4: Run** → PASS.
- [ ] **Step 5: Commit** `feat(security): add SslPinning`.

### Task 3: `DebugProxy`

**Files:**
- Create: `packages/mk_graphql/lib/src/security/debug_proxy.dart`; export from `mk_graphql.dart`
- Test: `packages/mk_graphql/test/debug_proxy_test.dart`

**Interfaces:**
- Produces:
  ```dart
  class DebugProxy {
    DebugProxy({required String host, required int port,
                bool Function()? enabled, bool allowInRelease = false});
    String findProxy(Uri uri);     // 'PROXY host:port' or 'DIRECT'
    void applyTo(Dio dio);         // wraps createHttpClient of the Dio's IOHttpClientAdapter, or of BOTH inner adapters when the adapter is a PinnedHttpClientAdapter (Task 2); sets findProxy; keeps any existing createHttpClient; order of applying pinning/proxy must not matter
  }
  ```
- Consumes: nothing from earlier tasks.

- [ ] **Step 1: Write failing tests**: `enabled → PROXY host:port`; `disabled → DIRECT`; `enabled() re-read per call`; `release mode ignores enabled unless allowInRelease` (inject the release flag through a `@visibleForTesting` static `isReleaseMode` override); `applyTo preserves a pre-existing createHttpClient`; `applyTo throws StateError for a non-IO adapter`.
- [ ] **Step 2: Run** → FAIL. **Step 3: Implement.** **Step 4: Run** → PASS.
- [ ] **Step 5: Commit** `feat(security): add DebugProxy`.

### Task 4: Wire `sslPinning` / `debugProxy` into `GraphQLClient`

**Files:**
- Modify: `packages/mk_graphql/lib/src/client/client.dart` (factory, `create`, `GraphQLClient._`, near `dispose` ~1347)
- Test: `packages/mk_graphql/test/client_security_test.dart`

**Interfaces:**
- Consumes: `SslPinning.applyTo`, `DebugProxy.applyTo`.
- Produces: parameters `SslPinning? sslPinning`, `DebugProxy? debugProxy` on factory and `create`.
  **Ruling:** `resetConnections()` is dropped — Dio's `IOHttpClientAdapter.close()` marks the adapter closed and later fetches throw, and it is unnecessary: pin routing and `findProxy` are both evaluated per request. Order of application: `sslPinning.applyTo` FIRST, then `debugProxy.applyTo`. Applying mutates the supplied Dio's adapter; document that. Passing a Dio already pinned throws StateError (Task 2 behavior).

- [ ] **Step 1: Write failing tests**: `sslPinning is applied to the supplied Dio` (`dio.httpClientAdapter is PinnedHttpClientAdapter`); `debugProxy is applied`; `both can be applied together`; `client created without either leaves the Dio adapter untouched`; `sslPinning with allowedHosts null pins only the hosts of url/wsUrl/sseUrl` (verify through `accepts` on an unrelated host).
- [ ] **Step 2: Run** → FAIL.
- [ ] **Step 3: Implement.** Apply to the single resolved `dioInstance` before `_buildPipeline`. When `sslPinning.allowedHosts == null`, the client passes a derived copy limited to the hosts of `url`/`wsUrl`/`sseUrl`. Platform check: first `grep -rn "dart:io" packages/mk_graphql/lib`; Task 2 already imports `dart:io`/`dio/io.dart` unconditionally. Ruling: no conditional import; when `kIsWeb` and `sslPinning`/`debugProxy` is configured, throw `UnsupportedError` with a clear message (test via an overridable `@visibleForTesting` web flag).
- [ ] **Step 4: Run** new tests + full suite → PASS.
- [ ] **Step 5: Commit** `feat(client): sslPinning and debugProxy options`.

### Task 5: WebSocket pinning/proxy feasibility spike (time-boxed)

**Files:**
- Modify (only if proven): `packages/mk_graphql/lib/src/link/transport/websocket_link.dart` (`WebSocketChannel.connect` at ~245)
- Test: `packages/mk_graphql/test/websocket_security_test.dart`

- [ ] **Step 1:** Try `IOWebSocketChannel.connect(uri, customClient: HttpClient())` for (a) proxy via `findProxy`, (b) pinning via `SslPinning.createPinnedHttpClient()` (Task 2: untrusted-roots context + fingerprint `badCertificateCallback`, a handshake-time check) passed as `customClient`; per connect, use it only when `isEnabled` and the host is pinned, else a normal client.
- [ ] **Step 2:** Write a test against an in-process `HttpServer.bindSecure` WebSocket server proving: wrong cert → connection fails; right cert → connects. Only keep an implementation whose test passes.
- [ ] **Step 3:** If proven, thread optional `SslPinning?`/`DebugProxy?` into `WebSocketLink` and the client's `WebSocketLink(...)` construction; if not, add nothing and record in Task 8's docs that WebSocket is not covered, with the reason. Either outcome is acceptable; the doc comments on `SslPinning`/`DebugProxy` must match what shipped.
- [ ] **Step 4:** Run full suite. **Step 5: Commit** `feat(websocket): pinning/proxy support` or `docs: note websocket not covered`.

### Task 6: Core docs, changelog, version

**Files:**
- Modify: `docs/mk_graphql/links.md` (replace "Customizing beyond the constructor"), `packages/mk_graphql/CHANGELOG.md`, `packages/mk_graphql/pubspec.yaml` (`version: 1.7.0`), `README.md` install snippet (`mk_graphql: ^1.7.0`), `docs/README.md` index
- Create: `docs/mk_graphql/ssl-pinning.md`, `docs/mk_graphql/debug-proxy.md`

- [ ] **Step 1:** Write docs: interceptor placement + example; pinning (getting fingerprint with `openssl x509 -fingerprint -sha256`, runtime flag, WebSocket status from Task 5, pinned-vs-proxy conflict and shared-flag example); debug proxy (HTTP Toolkit host/port, `10.0.2.2` for the Android emulator, CA trust, release-mode guard).
- [ ] **Step 2:** `dart format --set-exit-if-changed .`, `flutter analyze`, `flutter test` in `packages/mk_graphql` → clean.
- [ ] **Step 3: Commit** `docs: interceptors, ssl pinning, debug proxy; bump to 1.7.0`.

### Task 7: Scaffold `mk_graphql_inspector`

**Files:**
- Create: `packages/mk_graphql_inspector/{pubspec.yaml,README.md,CHANGELOG.md,LICENSE,analysis_options.yaml,lib/mk_graphql_inspector.dart}`, `.github/workflows/ci-mk_graphql_inspector.yml`, `.github/workflows/publish-mk_graphql_inspector.yml`
- Modify: root `pubspec.yaml` (workspace entry), root `README.md` (package table), `.gitignore` if needed

- [ ] **Step 1:** Create the package (version `0.1.0`, `resolution: workspace`, deps `flutter`, `mk_graphql: ^1.7.0`, `gql_exec`, `gql_link`, `gql`; dev `flutter_test`, `lints`). Copy the CI/publish workflows from the `mk_graphql` ones, replacing package name/dir/tag pattern (`mk_graphql_inspector-v…`).
- [ ] **Step 2:** `flutter pub get` at root, then `flutter test` in the package (no tests yet: should report none, not fail) and `flutter analyze`.
- [ ] **Step 3: Commit** `chore: scaffold mk_graphql_inspector`.

### Task 8: Models and `InspectorStore`

**Files:**
- Create: `lib/src/model/inspected_call.dart`, `lib/src/store/inspector_store.dart`
- Test: `test/inspector_store_test.dart`

**Interfaces:**
- Produces:
  ```dart
  enum InspectedStatus { pending, ok, graphqlError, transportError }
  class InspectedEvent { final DateTime at; final Object? data; final List<Map<String,dynamic>> errors; }
  class InspectedCall {            // mutable fields updated by the link
    final int id; final String operationName; final OperationType operationType;
    final String document; final Map<String,Object?> variables;
    final Map<String,String> requestHeaders; final DateTime startedAt;
    Duration? duration; InspectedStatus status; int? httpStatus;
    Object? responseData; List<Map<String,dynamic>> errors; String? transportError;
    final List<InspectedEvent> events;       // subscriptions; capped by the store's maxEventsPerCall
  }
  class InspectorStore extends ChangeNotifier {
    InspectorStore({int maxEntries = 500, int maxEventsPerCall = 200});
    List<InspectedCall> get calls;           // newest first, unmodifiable
    InspectedCall begin(InspectedCall Function(int id) build);
    void update(InspectedCall call);         // notifies; ignored if call was evicted/cleared
    void addEvent(InspectedCall call, InspectedEvent e);   // drops oldest beyond maxEventsPerCall
    void clear();
  }
  ```
- [ ] **Step 1: Failing tests**: `caps at maxEntries dropping oldest`; `calls are newest first`; `update on an evicted call does not re-add it`; `update after clear is ignored` (Review Focus 2); `addEvent caps at maxEventsPerCall` (Review Focus 3); `notifies listeners on begin/update/clear`.
- [ ] **Step 2: Run** → FAIL. **Step 3: Implement. Step 4: Run** → PASS. **Step 5: Commit** `feat(inspector): call model and capped store`.

### Task 9: `InspectorRedaction`

**Files:**
- Create: `lib/src/redaction/inspector_redaction.dart`
- Test: `test/inspector_redaction_test.dart`

**Interfaces:**
- Produces:
  ```dart
  class InspectorRedaction {
    const InspectorRedaction({Set<String> headerNames = _defaultHeaders,   // authorization, cookie, set-cookie (case-insensitive)
                              Set<String> keyFragments = _defaultKeys,     // password, token, secret, authorization, apikey, api_key
                              String mask = '***'});
    Map<String,String> headers(Map<String,String> h);
    Object? json(Object? value);   // deep copy; masks values whose key contains a fragment; non-encodable values → value.toString()
  }
  ```
- [ ] **Step 1: Failing tests**: header names matched case-insensitively; nested maps/lists masked; key-fragment match is case-insensitive (`accessToken`); input is not mutated; a `Stream`/`MultipartFile`-like object becomes a string, no throw (Review Focus 1).
- [ ] **Steps 2–5:** run FAIL → implement → PASS → commit `feat(inspector): capture-time redaction`.

### Task 10: `InspectorLink`

**Files:**
- Create: `lib/src/link/inspector_link.dart`
- Test: `test/inspector_link_test.dart`

**Interfaces:**
- Consumes: `InspectorStore`, `InspectorRedaction`.
- Produces: `class InspectorLink extends Link { InspectorLink({required InspectorStore store, required bool Function() isEnabled, InspectorRedaction redaction = const InspectorRedaction()}); }`

- [ ] **Step 1: Failing tests** (forward is a fake `NextLink`):
  - `records a successful query` (status ok, responseData, duration set, headers redacted).
  - `records GraphQL errors` (status graphqlError, errors present, response still yielded).
  - `records a transport exception and rethrows it` (status transportError).
  - `records each subscription event` and `marks complete`.
  - `disabled: forwards the very same stream and store stays empty` (`identical` check on the stream returned by forward).
  - `flag flipped off mid-flight: caller still gets the response, store gets nothing new` (Review Focus 2).
  - `variables with non-encodable values do not break the request` (Review Focus 1).
  - `an exception thrown while recording is swallowed` (store whose `begin` throws; response still delivered).
- [ ] **Step 2: Run** → FAIL. **Step 3: Implement** (check `isEnabled()` once at request start; if false return `forward!(request)` untouched; wrap recording in try/catch; use `request.context.entry<HttpLinkHeaders>()` for headers and response-context entries when present, else leave fields null). **Step 4: Run** → PASS.
- [ ] **Step 5: Commit** `feat(inspector): InspectorLink`.

### Task 11: `MkGraphQLInspector` facade (feature-flag control)

**Files:**
- Create: `lib/src/mk_graphql_inspector.dart`; export from `lib/mk_graphql_inspector.dart`
- Test: `test/mk_graphql_inspector_test.dart`

**Interfaces:**
- Consumes: `InspectorStore`, `InspectorLink`, `InspectorRedaction`.
- Produces:
  ```dart
  class MkGraphQLInspector {
    MkGraphQLInspector({ValueListenable<bool>? enabled, InspectorRedaction redaction = const InspectorRedaction(),
                        int maxEntries = 500, bool clearOnDisable = true});
    Link get link;  InspectorStore get store;  bool get isEnabled;     // false when `enabled` is null
    ValueListenable<bool> get enabledListenable;                        // for UI
    void dispose();                                                     // removes the flag listener
  }
  ```
- [ ] **Step 1: Failing tests**: `defaults to disabled without a flag`; `follows the flag true→false→true`; `flag off clears the store when clearOnDisable`; `flag off keeps the store when clearOnDisable is false`; `dispose stops reacting to the flag`; end-to-end with a real `GraphQLClient(interceptors: [inspector.link])` and a stub Dio adapter: recorded only while flag is on.
- [ ] **Steps 2–5:** FAIL → implement → PASS → commit `feat(inspector): flag-driven facade`.

### Task 12: Export helpers

**Files:**
- Create: `lib/src/export/call_export.dart`
- Test: `test/call_export_test.dart`

**Interfaces:**
- Produces: `String toCurl(InspectedCall call, {required String endpoint})`, `String toJson(InspectedCall call)` (pretty, uses already-redacted data).
- [ ] **Step 1: Failing tests**: curl contains `-X POST`, each (redacted) header as `-H`, and the JSON body `{"query":…,"variables":…,"operationName":…}` single-quote-escaped (a document containing `'` is escaped correctly); `toJson` round-trips through `jsonDecode`.
- [ ] **Steps 2–5:** FAIL → implement → PASS → commit `feat(inspector): cURL and JSON export`.

### Task 13: UI — list, detail, overlay, `open`

**Files:**
- Create: `lib/src/ui/{inspector_list_page.dart,inspector_detail_page.dart,inspector_overlay.dart}`
- Modify: `lib/src/mk_graphql_inspector.dart` (`void open(BuildContext context)`), export file
- Test: `test/ui/inspector_ui_test.dart`

**Interfaces:**
- Produces: `InspectorOverlay({required MkGraphQLInspector inspector, required Widget child, GlobalKey<NavigatorState>? navigatorKey})` (draggable button with count badge, rendered only while `inspector.isEnabled`; opens the list page through `navigatorKey` since a `MaterialApp.builder` sits above the Navigator); `MkGraphQLInspector.open(BuildContext)`.
- [ ] **Step 1: Failing widget tests**: `overlay hidden while disabled, shown when flag turns on`; `badge shows call count`; `list shows newest first`; `search by operation name filters`; `type and status filters`; `clear button empties the store`; `tapping a row opens detail with Overview/Request/Response tabs`; `subscription call shows event log`; `copy cURL puts text on the clipboard` (mock `SystemChannels.platform`); `flag off while the list page is open pops back to an empty state without throwing`.
- [ ] **Step 2: Run** → FAIL. **Step 3: Implement** with plain Material widgets and the host `Theme`, listening to `store` and `enabledListenable`. **Step 4: Run** → PASS.
- [ ] **Step 5: Commit** `feat(inspector): inspector UI and overlay`.

### Task 14: Example app, docs, final verification

**Files:**
- Modify: `example/pubspec.yaml` (add `mk_graphql_inspector`), `example/lib/di/network_module.dart` (add `interceptors: [inspector.link]`), `example/lib/main.dart` (wrap with `InspectorOverlay`), `example/lib/features/optimizations/optimizations_page.dart` (toggle switch driving a `ValueNotifier<bool>`)
- Create: `docs/mk_graphql_inspector/{getting-started.md,feature-flags.md,redaction.md}`, update `packages/mk_graphql_inspector/README.md`, `docs/README.md`

- [ ] **Step 1:** Wire the example; feature-flag doc shows a `ValueNotifier` fed by a remote-config stand-in with a per-user condition, and states the pinned+proxy rule.
- [ ] **Step 2:** In each of `packages/mk_graphql`, `packages/mk_graphql_inspector`, `example`: `dart format --set-exit-if-changed .`, `flutter analyze`, `flutter test` → all clean/passing.
- [ ] **Step 3:** Run the example (`flutter run -d macos`), toggle the switch: overlay appears, a query appears in the list with the `Authorization` value masked, toggling off hides the overlay and empties the list.
- [ ] **Step 4: Commit** `docs+example: wire up traffic inspector`.
