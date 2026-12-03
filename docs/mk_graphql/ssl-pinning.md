# SSL Pinning

Certificate pinning makes the client accept only a server whose certificate you already know, so a rogue or compromised certificate authority (or a re-signing proxy) cannot read or alter your traffic.

```dart
final client = GraphQLClient(
  url: 'https://api.example.com/graphql',
  wsUrl: 'wss://api.example.com/graphql',
  sslPinning: SslPinning(
    sha256Fingerprints: {
      'AB:CD:...:EF', // current leaf certificate
      '12:34:...:90', // next certificate, for rotation
    },
  ),
);
```

## Getting the fingerprint

`mk_graphql` pins the SHA-256 digest of the server's DER-encoded **leaf** certificate:

```sh
openssl s_client -connect api.example.com:443 </dev/null 2>/dev/null \
  | openssl x509 -noout -fingerprint -sha256
```

The output looks like `sha256 Fingerprint=AB:CD:...`. Pass the hex part. Case and `:` separators don't matter. Each value must be a 64-character hex digest, and at least one is required; otherwise `SslPinning` throws `ArgumentError`.

## What is checked

- The check runs **during the TLS handshake**, so a server with the wrong certificate fails before any request bytes (headers, tokens, body) are sent. The request fails with a `DioException` of type `badCertificate`.
- Pinned hosts trust **exactly** the pinned leaf fingerprint. There is no chain or expiry check and no system root is consulted for them. This means a renewed certificate with a new key will fail until the app knows its fingerprint, so plan rotation: ship the next certificate's fingerprint in a release before the server switches.
- Other hosts, and every host while pinning is disabled, use the original adapter with normal trust.

## Scope: which hosts

`allowedHosts` limits pinning to some hosts. When omitted, the client pins the hosts of `url`, `wsUrl` and `sseUrl`, so third-party hosts (for example a file CDN you reach through the same `Dio`) are left alone. When you set `allowedHosts` explicitly it must contain at least one host of `url`, `wsUrl` or `sseUrl` (bare host names, no scheme, port or path; case and trailing dots are ignored), otherwise `GraphQLClient` throws `ArgumentError`. A typo or an `api.example.com:443` entry would otherwise leave an app that looks pinned but is not. Pinning only some of the endpoint hosts is allowed.

```dart
SslPinning(
  sha256Fingerprints: {fingerprint},
  allowedHosts: {'api.example.com', 'auth.example.com'},
)
```

## What is covered

- Queries and mutations, SSE subscriptions and token-refresh calls, which all go through the client's `Dio`.
- WebSocket subscriptions from `wsUrl`. Each connect is pinned at handshake time.
- **Not covered**: a `subscriptionLink` you pass yourself, and any other `Dio` or `HttpClient` in your app.

## Turning pinning off at runtime

`enabled` is evaluated on every request (and every WebSocket connect), so a remote flag takes effect on the next request:

```dart
SslPinning(
  sha256Fingerprints: {fingerprint},
  enabled: () => remoteConfig.pinningEnabled,
)
```

An already-open WebSocket stays as it was until it reconnects.

## Local development

A cleartext URL (`http://`, `ws://`) to an enabled, in-scope pinned host **fails closed**: there is no handshake to pin, so the request is rejected instead of silently going out unprotected. In local development either use `https://` or turn pinning off:

```dart
SslPinning(
  sha256Fingerprints: {fingerprint},
  enabled: () => !kDebugMode,
)
```

## Using it with a debug proxy

A proxy that re-signs TLS presents its own certificate, which pinning rejects by design. Share one flag so only one of them is active:

```dart
final proxying = ValueNotifier(false);

final client = GraphQLClient(
  url: endpoint,
  sslPinning: SslPinning(
    sha256Fingerprints: {fingerprint},
    enabled: () => !proxying.value,
  ),
  debugProxy: DebugProxy(
    host: 'localhost',
    port: 8000,
    enabled: () => proxying.value,
  ),
);
```

See [Debug Proxy](debug-proxy.md).

## Using your own Dio

`GraphQLClient(dio: myDio, sslPinning: ...)` pins `myDio`. **This replaces its adapter**, so the instance you passed is changed. If you build the `Dio` elsewhere and don't use `GraphQLClient` for it, apply the policy yourself:

```dart
final dio = Dio();
SslPinning(sha256Fingerprints: {fingerprint}).applyTo(
  dio,
  configurePinnedClient: (client) {
    client.userAgent = 'my-app/1.0';
    client.connectionTimeout = const Duration(seconds: 10);
  },
);
```

Pinned requests use their own `HttpClient`. Settings the app applied to the original adapter's `createHttpClient` (proxy, timeouts, user agent, connection limits) are **not** mirrored to it. Repeat them in `configurePinnedClient`.

`applyTo` (and so the `sslPinning` parameter) throws `StateError` if the adapter is not the IO adapter, or is already pinned.

## Limitations

- **Web is unsupported.** The browser owns TLS. Passing `sslPinning` on web throws `UnsupportedError`; leave it out of web builds.
- The pinned client trusts only in-scope hosts with a matching leaf. **Redirects are not followed on pinned hosts**: a 3xx answer surfaces as the normal Dio response or error (`DioExceptionType.badResponse`), so a pinned request is never re-sent over cleartext or to another host. A pinned GraphQL endpoint should not redirect; point `url` at the final address. Pinned WebSocket connects likewise refuse a redirect to a cleartext URL.
- Pinning protects against a bad certificate, not against a compromised device or a patched app.
