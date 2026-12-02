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
/// adapter with normal trust. The switch is evaluated per request.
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
       _allowedHosts = allowedHosts?.map((h) => h.toLowerCase()).toSet() {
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

  final Set<String> _fingerprints;
  final bool Function()? _enabled;
  final Set<String>? _allowedHosts;

  static String _normalize(String f) =>
      f.replaceAll(RegExp(r'[:\s]'), '').toLowerCase();

  /// Whether pinning is currently enforced.
  bool get isEnabled => _enabled?.call() ?? true;

  /// Returns whether [derCertificate] is acceptable for [host].
  bool accepts({required List<int> derCertificate, required String host}) {
    if (!isEnabled) return true;
    final hosts = _allowedHosts;
    if (hosts != null && !hosts.contains(host.toLowerCase())) return true;
    return _fingerprints.contains(sha256.convert(derCertificate).toString());
  }

  /// Creates an [HttpClient] that trusts only certificates accepted by this
  /// policy.
  ///
  /// No roots are trusted, so every certificate reaches
  /// `badCertificateCallback` during the handshake, where it is accepted only
  /// when [accepts] returns `true`.
  HttpClient createPinnedHttpClient() {
    final client = HttpClient(
      context: SecurityContext(withTrustedRoots: false),
    );
    client.badCertificateCallback = (cert, host, port) =>
        accepts(derCertificate: cert.der, host: host);
    return client;
  }

  bool _isPinnedHost(String host) =>
      _allowedHosts == null || _allowedHosts.contains(host.toLowerCase());

  /// Replaces [dio]'s adapter with a [PinnedHttpClientAdapter] wrapping the
  /// current [IOHttpClientAdapter].
  ///
  /// Throws a [StateError] if the adapter is not an [IOHttpClientAdapter]
  /// (e.g. on web) or is already a [PinnedHttpClientAdapter], since pinning
  /// cannot be enforced (or must not be applied twice).
  void applyTo(Dio dio) {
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
    dio.httpClientAdapter = PinnedHttpClientAdapter(this, adapter);
  }
}

/// Routes each request to a pinned adapter when pinning is enabled and the
/// host is pinned, otherwise to the original adapter.
class PinnedHttpClientAdapter implements HttpClientAdapter {
  PinnedHttpClientAdapter(this.pinning, IOHttpClientAdapter original)
    : defaultAdapter = original,
      pinnedAdapter = IOHttpClientAdapter(
        createHttpClient: pinning.createPinnedHttpClient,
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
    try {
      return await pinnedAdapter.fetch(options, requestStream, cancelFuture);
    } on DioException catch (e) {
      if (_isTlsFailure(e.error)) {
        throw DioException.badCertificate(
          requestOptions: options,
          error: e.error,
        );
      }
      rethrow;
    } on Object catch (e) {
      if (_isTlsFailure(e)) {
        throw DioException.badCertificate(requestOptions: options, error: e);
      }
      rethrow;
    }
  }

  static bool _isTlsFailure(Object? e) =>
      e is HandshakeException || e is CertificateException;

  @override
  void close({bool force = false}) {
    defaultAdapter.close(force: force);
    pinnedAdapter.close(force: force);
  }
}
