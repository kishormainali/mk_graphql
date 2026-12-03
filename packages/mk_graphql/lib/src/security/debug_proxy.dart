import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';

import 'ssl_pinning.dart';

/// Routes a [Dio]'s HTTP traffic through a development proxy such as
/// HTTP Toolkit or Charles.
///
/// Notes:
/// * The proxy re-signs TLS, so the device or emulator must trust the tool's
///   CA certificate.
/// * [SslPinning] will (intentionally) reject proxied TLS for pinned hosts.
///   Share one flag between the two (`enabled: () => !debugProxy`) or disable
///   pinning while proxying.
/// * `GraphQLClient` also proxies its own WebSocket link (`WebSocketLink`
///   `debugProxy:`); `applyTo` itself only touches the [Dio] adapters.
/// * Supported order: apply [SslPinning] first, then [DebugProxy], so both the
///   pinned and the default route are proxied. Applying the proxy first and
///   pinning afterwards is not supported (the pinned route would be direct).
/// * The proxy is never used in release builds unless [allowInRelease] is
///   `true`.
class DebugProxy {
  /// Creates a proxy configuration for [host]:[port].
  ///
  /// [enabled] is re-read for every request; `null` means always enabled.
  DebugProxy({
    required String host,
    required int port,
    bool Function()? enabled,
    this.allowInRelease = false,
  }) : host = host.trim(),
       port = port,
       _enabled = enabled {
    if (this.host.isEmpty) {
      throw ArgumentError.value(host, 'host', 'must not be empty');
    }
    if (port < 1 || port > 65535) {
      throw ArgumentError.value(port, 'port', 'must be in 1..65535');
    }
  }

  final String host;
  final int port;
  final bool allowInRelease;
  final bool Function()? _enabled;

  /// Overrides [kReleaseMode] in tests.
  @visibleForTesting
  static bool? isReleaseMode;

  /// Proxy configuration string for [HttpClient.findProxy].
  String findProxy(Uri uri) {
    final release = isReleaseMode ?? kReleaseMode;
    if (release && !allowInRelease) return 'DIRECT';
    return (_enabled?.call() ?? true) ? 'PROXY $host:$port' : 'DIRECT';
  }

  /// Installs the proxy on [dio]'s adapter.
  ///
  /// Handles a plain [IOHttpClientAdapter] and a [PinnedHttpClientAdapter]
  /// (both inner adapters). Throws a [StateError] for any other adapter.
  void applyTo(Dio dio) {
    final adapter = dio.httpClientAdapter;
    if (adapter is IOHttpClientAdapter) {
      _wrap(adapter);
    } else if (adapter is PinnedHttpClientAdapter) {
      _wrap(adapter.defaultAdapter);
      _wrap(adapter.pinnedAdapter);
    } else {
      throw StateError(
        'DebugProxy requires an IOHttpClientAdapter, '
        'found ${adapter.runtimeType}.',
      );
    }
  }

  void _wrap(IOHttpClientAdapter adapter) {
    final previous = adapter.createHttpClient;
    adapter.createHttpClient = () {
      final client = previous?.call() ?? HttpClient();
      client.findProxy = findProxy;
      return client;
    };
  }
}
