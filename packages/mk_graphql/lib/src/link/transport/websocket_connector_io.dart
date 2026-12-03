import 'dart:io';

import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../security/debug_proxy.dart';
import '../../security/ssl_pinning.dart';

/// A freshly opened socket plus the cleanup to run once it is finished with.
typedef WebSocketConnection = ({
  WebSocketChannel channel,
  void Function() release,
});

/// Opens a WebSocket on its own [HttpClient].
///
/// When [sslPinning] is enabled and pins `uri.host`, the client is
/// `SslPinning.createPinnedHttpClient()` (handshake-time fingerprint check,
/// no system roots); otherwise it is a plain client. [debugProxy] is applied
/// to whichever client is used, so a proxy that re-signs TLS fails a pinned
/// host, as for HTTP. A cleartext (`ws://`) URL for a pinned host throws a
/// [StateError] instead of connecting unpinned, and a redirect of the upgrade
/// request to a cleartext URL is refused on a pinned client. The client is closed by the
/// returned `release`.
WebSocketConnection connectWebSocket(
  Uri uri, {
  Iterable<String>? protocols,
  SslPinning? sslPinning,
  DebugProxy? debugProxy,
  void Function(Object client)? onClientCreated,
}) {
  if (sslPinning == null && debugProxy == null) {
    return (
      channel: WebSocketChannel.connect(uri, protocols: protocols),
      release: () {},
    );
  }
  final pinned =
      sslPinning != null &&
      sslPinning.isEnabled &&
      sslPinning.pinsHost(uri.host);
  if (pinned && uri.scheme != 'wss' && uri.scheme != 'https') {
    // No TLS means no handshake to pin: fail closed instead of connecting in
    // cleartext on a client that merely looks pinned.
    throw StateError(
      'Host ${uri.host} is pinned but the URL is cleartext (${uri.scheme}); '
      'use wss:// or disable pinning via enabled().',
    );
  }
  final client = pinned ? sslPinning.createPinnedHttpClient() : HttpClient();
  if (debugProxy != null) client.findProxy = debugProxy.findProxy;
  if (pinned) {
    // dart:io follows redirects of the upgrade request and offers no switch to
    // turn that off, so refuse every non-TLS connection on the pinned client:
    // a redirect to `http://` would otherwise re-send the upgrade request
    // (headers included) in cleartext.
    client.connectionFactory = sslPinning.connectPinned;
  }
  onClientCreated?.call(client);
  final channel = IOWebSocketChannel.connect(
    uri,
    protocols: protocols,
    customClient: client,
  );
  return (channel: channel, release: () => client.close(force: true));
}
