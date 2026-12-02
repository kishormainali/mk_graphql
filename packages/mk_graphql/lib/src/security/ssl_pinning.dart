import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';

/// Certificate pinning based on the SHA-256 fingerprint of the server's
/// DER-encoded leaf certificate.
///
/// Pinning only ever tightens trust: it is layered on top of the normal TLS
/// chain validation and can never make an otherwise untrusted certificate
/// acceptable.
///
/// Note: Dio invokes `IOHttpClientAdapter.validateCertificate` once the
/// response headers have arrived (after the request was written), not during
/// the TLS handshake. The check is therefore evaluated per request, and a
/// rejected request may already have been sent to the server.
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

  /// Installs this policy on [dio]'s [IOHttpClientAdapter].
  ///
  /// Throws a [StateError] if the adapter is not an [IOHttpClientAdapter]
  /// (e.g. on web), since pinning cannot be enforced there.
  void applyTo(Dio dio) {
    final adapter = dio.httpClientAdapter;
    if (adapter is! IOHttpClientAdapter) {
      throw StateError(
        'SslPinning requires an IOHttpClientAdapter, '
        'found ${adapter.runtimeType}.',
      );
    }
    adapter.validateCertificate = (cert, host, port) =>
        cert != null && accepts(derCertificate: cert.der, host: host);
  }
}
