# Feature Flags

The inspector is meant to be switched on for a subset of people (internal testers, a support session, a staging user) without shipping a different build. It takes a `ValueListenable<bool>` and follows it live.

## The per-user pattern

Feed a `ValueNotifier<bool>` from your remote config and pass it as `enabled`:

```dart
final flag = ValueNotifier<bool>(false); // default OFF, like production

final sub = remoteConfig.onChange.listen(
  (config) => flag.value = config.boolFor('inspector') && user.isInternal,
);

final inspector = MkGraphQLInspector(enabled: flag);
final client = GraphQLClient(
  url: endpoint,
  interceptors: [inspector.link],
);
```

`remoteConfig` and `user` stand for your own remote-config SDK and session. The rule that combines them (here: the remote switch is on and the signed-in user is internal) is yours, which is how the flag becomes per-user. Re-evaluate it when the user signs in or out as well as when the remote value changes.

Wire everything once at startup and leave it. There is no re-wiring when the flag changes.

## What a flip does

| Flag | Effect |
|---|---|
| `false` to `true` | The link starts recording from the next request. The overlay button appears. Nothing recorded earlier exists. |
| `true` to `false` | The overlay disappears, the link goes back to a pass-through, and `inspector.open` does nothing. With `clearOnDisable: true` (the default) every recorded call is discarded. |

Set `clearOnDisable: false` to keep recorded calls across an off/on cycle. They are still hidden while the flag is off: the list page shows nothing when disabled.

A flag that throws when read counts as off. The inspector never breaks the app because of its flag.

## Defaults and production

With no `enabled` argument the inspector is always off. Keep the default off in release builds and turn it on only through the flag. When the flag is off, the cost is one boolean read per request.

Because the store keeps request and response bodies in memory, a flag that stays off also means nothing sensitive is held. Recorded data is [redacted at capture time](redaction.md) either way.

## Combining with SSL pinning and the debug proxy

If you also use the [debug proxy](../mk_graphql/debug-proxy.md), remember that a re-signed proxy connection fails [SSL pinning](../mk_graphql/ssl-pinning.md) by design. Pinning must be off while proxying, and the proxy page shows how to share one flag between the two. The inspector itself does not touch the transport, so it works with pinning on, with the proxy on, or with neither: it records at the link level, before the transport.

A per-user setup therefore often has two independent flags: one for the inspector (safe for any user) and one for the proxy (developers only, which also turns pinning off).
