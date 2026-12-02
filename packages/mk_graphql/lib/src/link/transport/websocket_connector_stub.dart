import 'package:web_socket_channel/web_socket_channel.dart';

import '../../security/debug_proxy.dart';
import '../../security/ssl_pinning.dart';

/// A freshly opened socket plus the cleanup to run once it is finished with.
typedef WebSocketConnection = ({
  WebSocketChannel channel,
  void Function() release,
});

/// Platforms without `dart:io` (web): the browser owns TLS and proxying, so
/// pinning and proxying cannot be applied. [GraphQLClient] rejects them there.
WebSocketConnection connectWebSocket(
  Uri uri, {
  Iterable<String>? protocols,
  SslPinning? sslPinning,
  DebugProxy? debugProxy,
  void Function(Object client)? onClientCreated,
}) => (
  channel: WebSocketChannel.connect(uri, protocols: protocols),
  release: () {},
);
