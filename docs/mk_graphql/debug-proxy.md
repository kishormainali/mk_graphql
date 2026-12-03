# Debug Proxy

`debugProxy` routes the client's HTTP, SSE and WebSocket traffic through a development proxy such as [HTTP Toolkit](https://httptoolkit.com), Charles or mitmproxy, so you can inspect real requests from a device or emulator.

```dart
final client = GraphQLClient(
  url: 'https://api.example.com/graphql',
  wsUrl: 'wss://api.example.com/graphql',
  debugProxy: DebugProxy(
    host: '192.168.1.20', // the machine running the proxy
    port: 8000,           // HTTP Toolkit's default
  ),
);
```

## Options

- `host`, `port`: where the proxy listens. `host` must not be empty and `port` must be 1 to 65535, otherwise `ArgumentError`.
- `enabled`: re-read for **every request** (and WebSocket connect), so a flag takes effect on the next request. `null` means always on.
- `allowInRelease`: defaults to `false`. In a release build the proxy is forced to `DIRECT` unless you set this to `true`.

## Reaching the proxy

- iOS simulator and desktop: `localhost`.
- Android emulator: the host machine is `10.0.2.2`, so use `host: '10.0.2.2'`.
- Physical device: the machine's LAN address.

## Trusting the proxy's certificate

The proxy decrypts HTTPS by re-signing it with its own CA, so the device or emulator must trust that CA. HTTP Toolkit and Charles each have a guide for installing it. Without it, requests fail with a certificate error.

## Pinning and the proxy

A re-signed connection fails [SSL pinning](ssl-pinning.md) by design. While proxying, turn pinning off. Share one flag:

```dart
final proxying = ValueNotifier(false);

final client = GraphQLClient(
  url: endpoint,
  sslPinning: SslPinning(
    sha256Fingerprints: {fingerprint},
    enabled: () => !proxying.value,
  ),
  debugProxy: DebugProxy(
    host: '10.0.2.2',
    port: 8000,
    enabled: () => proxying.value,
  ),
);
```

The client applies pinning first and the proxy second, so both the pinned and the normal route are proxied. If you wire your own `Dio`, keep that order: `SslPinning.applyTo(dio)`, then `DebugProxy.applyTo(dio)`.

## Using your own Dio

`GraphQLClient(dio: myDio, debugProxy: ...)` modifies the adapter of `myDio`. Without `GraphQLClient`:

```dart
DebugProxy(host: 'localhost', port: 8000).applyTo(dio);
```

`applyTo` throws `StateError` if the adapter is not an IO adapter. A `subscriptionLink` you supply yourself is not proxied.

## Limitations

- Web is unsupported. Passing `debugProxy` on web throws `UnsupportedError`.
- Never ship `allowInRelease: true` to users: it sends their traffic to whatever listens on that address.
