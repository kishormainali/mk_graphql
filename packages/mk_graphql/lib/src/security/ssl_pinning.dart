import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:meta/meta.dart';

/// Certificate pinning based on the SHA-256 fingerprint of the server's
/// DER-encoded leaf certificate.
///
/// Pinned hosts trust exactly the pinned leaf fingerprint: no chain or expiry
/// check is made, and no system or bundled root is trusted for them. The check
/// is made during the TLS handshake, so a mismatching server fails before any
/// request bytes (headers, auth tokens, body) are sent. Hosts that are not
/// pinned, or every host while [isEnabled] is `false`, use the original
/// adapter with normal trust. The switch is evaluated per request. A cleartext
/// (non-`https`) request to a pinned host fails closed with a
/// [DioExceptionType.badCertificate] before anything is sent, since there is
/// no handshake to pin.
///
/// The pinned route uses its own [HttpClient]. Settings the app applied to the
/// original adapter's `createHttpClient` (proxy, timeouts, user agent,
/// connection limits, ...) are NOT mirrored to it; repeat them through
/// `configurePinnedClient` in [applyTo]. The pinned client is strict and
/// independent of [isEnabled]: it accepts only in-scope hosts whose leaf
/// matches a pinned fingerprint. Redirects are NOT followed on pinned hosts
/// (a 3xx is surfaced as the normal Dio response or error), so a pinned
/// request can never be re-sent over cleartext or to another host.
/// `WebSocketLink` takes the same policy and pins each WebSocket connect the
/// same way, via [createPinnedHttpClient]; a `ws://` URL for a pinned host
/// throws instead of connecting.
class SslPinning {
  /// Creates a pinning policy.
  ///
  /// [sha256Fingerprints] are hex SHA-256 digests of the DER certificate, with
  /// or without `:` separators, in any case. At least one is required, and
  /// each must be a valid 64 character hex digest.
  ///
  /// [enabled] is re-read on every check; when it returns `false` pinning is
  /// skipped. [allowedHosts], when non-null, restricts pinning to those hosts;
  /// `null` pins every host.
  SslPinning({
    required Set<String> sha256Fingerprints,
    bool Function()? enabled,
    Set<String>? allowedHosts,
  }) : _fingerprints = sha256Fingerprints.map(_normalize).toSet(),
       _enabled = enabled,
       _allowedHosts = allowedHosts?.map(_normalizeHost).toSet() {
    if (_fingerprints.isEmpty) {
      throw ArgumentError.value(
        sha256Fingerprints,
        'sha256Fingerprints',
        'must contain at least one fingerprint',
      );
    }
    final valid = RegExp(r'^[0-9a-f]{64}$');
    for (final f in _fingerprints) {
      if (!valid.hasMatch(f)) {
        throw ArgumentError.value(
          f,
          'sha256Fingerprints',
          'is not a valid SHA-256 hex fingerprint',
        );
      }
    }
  }

  SslPinning._copy(SslPinning source, Set<String> allowedHosts)
    : _fingerprints = source._fingerprints,
      _enabled = source._enabled,
      _allowedHosts = allowedHosts.map(_normalizeHost).toSet();

  final Set<String> _fingerprints;
  final bool Function()? _enabled;
  final Set<String>? _allowedHosts;

  /// The normalized explicit `allowedHosts`, or `null` when every host is
  /// pinned.
  @internal
  Set<String>? get allowedHostsOrNull => _allowedHosts;

  /// Whether this policy has no `allowedHosts` and so pins every host.
  @internal
  bool get pinsAllHosts => _allowedHosts == null;

  /// Returns a copy of this policy restricted to [hosts], sharing the
  /// fingerprints and the [enabled] switch. Used by `GraphQLClient` to limit a
  /// policy without `allowedHosts` to the client's own endpoints.
  @internal
  SslPinning withAllowedHosts(Set<String> hosts) =>
      SslPinning._copy(this, hosts);

  static String _normalize(String f) =>
      f.replaceAll(RegExp(r'[:\s]'), '').toLowerCase();

  static String _normalizeHost(String h) {
    var host = h.trim().toLowerCase();
    while (host.endsWith('.')) {
      host = host.substring(0, host.length - 1);
    }
    return host;
  }

  /// Whether pinning is currently enforced.
  bool get isEnabled => _enabled?.call() ?? true;

  /// Returns whether [derCertificate] is acceptable for [host].
  bool accepts({required List<int> derCertificate, required String host}) {
    if (!isEnabled) return true;
    final hosts = _allowedHosts;
    if (hosts != null && !hosts.contains(_normalizeHost(host))) return true;
    return _matches(derCertificate);
  }

  bool _matches(List<int> der) =>
      _fingerprints.contains(sha256.convert(der).toString());

  /// Creates an [HttpClient] that trusts only the pinned leaf fingerprints.
  ///
  /// No roots are trusted, so every certificate reaches
  /// `badCertificateCallback` during the handshake. The callback is strict and
  /// ignores [isEnabled]: it returns `true` only when the host is in the pin
  /// scope AND the certificate's SHA-256 matches a pinned fingerprint. Any
  /// other host (for example a redirect target) fails closed.
  HttpClient createPinnedHttpClient() {
    final client = HttpClient(
      context: SecurityContext(withTrustedRoots: false),
    );
    client.badCertificateCallback = (cert, host, port) =>
        _isPinnedHost(host) && _matches(cert.der);
    return client;
  }

  /// A `connectionFactory` for a pinned [HttpClient] that refuses every
  /// non-TLS connection (such as a redirect to `http://`) and otherwise
  /// connects like the client would: a TLS socket checked against the pinned
  /// fingerprints, or a plain socket to the proxy when one is used (the client
  /// then tunnels and upgrades it itself).
  @internal
  Future<ConnectionTask<Socket>> connectPinned(
    Uri url,
    String? proxyHost,
    int? proxyPort,
  ) {
    if (url.scheme != 'https' && url.scheme != 'wss') {
      throw SocketException(
        'Refusing cleartext connection to ${url.host} on a pinned client '
        '(${url.scheme}://).',
      );
    }
    if (proxyHost != null) {
      return Socket.startConnect(proxyHost, proxyPort!);
    }
    return SecureSocket.startConnect(
      url.host,
      url.port,
      context: SecurityContext(withTrustedRoots: false),
      onBadCertificate: (cert) => _isPinnedHost(url.host) && _matches(cert.der),
    );
  }

  bool _isPinnedHost(String host) =>
      _allowedHosts == null || _allowedHosts.contains(_normalizeHost(host));

  /// Whether [host] is in this policy's pin scope (ignores [isEnabled]).
  @internal
  bool pinsHost(String host) => _isPinnedHost(host);

  /// Replaces [dio]'s adapter with a [PinnedHttpClientAdapter] wrapping the
  /// current [IOHttpClientAdapter].
  ///
  /// Throws a [StateError] if the adapter is not an [IOHttpClientAdapter]
  /// (e.g. on web) or is already a [PinnedHttpClientAdapter], since pinning
  /// cannot be enforced (or must not be applied twice).
  ///
  /// Settings from the original adapter's `createHttpClient` are NOT mirrored
  /// to the pinned route. [configurePinnedClient] is called on the pinned
  /// [HttpClient] right after it is created, before use; repeat proxy,
  /// timeout, user agent and similar settings there.
  void applyTo(
    Dio dio, {
    void Function(HttpClient client)? configurePinnedClient,
  }) {
    final adapter = dio.httpClientAdapter;
    if (adapter is PinnedHttpClientAdapter) {
      throw StateError('SslPinning is already applied to this Dio instance.');
    }
    if (adapter is! IOHttpClientAdapter) {
      throw StateError(
        'SslPinning requires an IOHttpClientAdapter, '
        'found ${adapter.runtimeType}.',
      );
    }
    dio.httpClientAdapter = PinnedHttpClientAdapter(
      this,
      adapter,
      configurePinnedClient: configurePinnedClient,
    );
  }
}

/// Routes each request to a pinned adapter when pinning is enabled and the
/// host is pinned, otherwise to the original adapter.
class PinnedHttpClientAdapter implements HttpClientAdapter {
  PinnedHttpClientAdapter(
    this.pinning,
    IOHttpClientAdapter original, {
    void Function(HttpClient client)? configurePinnedClient,
  }) : defaultAdapter = original,
       pinnedAdapter = IOHttpClientAdapter(
         createHttpClient: () {
           final client = pinning.createPinnedHttpClient();
           configurePinnedClient?.call(client);
           return client;
         },
       );

  final SslPinning pinning;

  /// The original adapter, used for unpinned hosts and when disabled.
  @internal
  final IOHttpClientAdapter defaultAdapter;

  /// The adapter that trusts only the pinned fingerprints.
  @internal
  final IOHttpClientAdapter pinnedAdapter;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (!pinning.isEnabled || !pinning._isPinnedHost(options.uri.host)) {
      return defaultAdapter.fetch(options, requestStream, cancelFuture);
    }
    if (options.uri.scheme != 'https') {
      // Cleartext has no handshake to pin; fail before any bytes are sent.
      final message =
          'Host ${options.uri.host} is pinned but the URL is cleartext '
          '(${options.uri.scheme}); use https:// or disable pinning via '
          'enabled().';
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.badCertificate,
        error: StateError(message),
        message: message,
      );
    }
    // Never follow redirects on the pinned route: a 3xx to `http://` would
    // otherwise be re-sent (headers, body) in cleartext inside the pinned
    // client. The 3xx surfaces as the normal Dio response/error instead.
    final pinnedOptions = options.copyWith(followRedirects: false);
    try {
      return await pinnedAdapter.fetch(
        pinnedOptions,
        requestStream,
        cancelFuture,
      );
    } on DioException catch (e, st) {
      if (_isCertFailure(e.error)) {
        Error.throwWithStackTrace(
          DioException.badCertificate(requestOptions: options, error: e.error),
          st,
        );
      }
      rethrow;
    } on Object catch (e, st) {
      if (_isCertFailure(e)) {
        Error.throwWithStackTrace(
          DioException.badCertificate(requestOptions: options, error: e),
          st,
        );
      }
      rethrow;
    }
  }

  static bool _isCertFailure(Object? e) =>
      e is CertificateException ||
      (e is HandshakeException && e.toString().contains('CERTIFICATE_VERIFY'));

  @override
  void close({bool force = false}) {
    defaultAdapter.close(force: force);
    pinnedAdapter.close(force: force);
  }
}
