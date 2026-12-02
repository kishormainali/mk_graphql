import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mk_graphql/mk_graphql.dart';

void main() {
  final der = utf8.encode('synthetic-certificate');
  final fingerprint = sha256.convert(der).toString();
  final colonUpper = fingerprint
      .toUpperCase()
      .replaceAllMapped(RegExp(r'..'), (m) => '${m[0]}:')
      .replaceFirst(RegExp(r':$'), '');

  group('SslPinning', () {
    test('accepts matching fingerprint', () {
      final pin = SslPinning(sha256Fingerprints: {fingerprint});
      expect(pin.accepts(derCertificate: der, host: 'a.test'), isTrue);
    });

    test('rejects different fingerprint', () {
      final pin = SslPinning(sha256Fingerprints: {fingerprint});
      expect(
        pin.accepts(derCertificate: utf8.encode('other'), host: 'a.test'),
        isFalse,
      );
    });

    test('fingerprint formats normalize', () {
      for (final f in [
        colonUpper,
        fingerprint.toUpperCase(),
        fingerprint.toLowerCase(),
        '  $fingerprint \n',
      ]) {
        final pin = SslPinning(sha256Fingerprints: {f});
        expect(
          pin.accepts(derCertificate: der, host: 'a.test'),
          isTrue,
          reason: f,
        );
      }
    });

    test('disabled accepts anything', () {
      final pin = SslPinning(
        sha256Fingerprints: {fingerprint},
        enabled: () => false,
      );
      expect(pin.isEnabled, isFalse);
      expect(
        pin.accepts(derCertificate: utf8.encode('other'), host: 'a.test'),
        isTrue,
      );
    });

    test('enabled() is re-read on every call', () {
      var on = true;
      final pin = SslPinning(
        sha256Fingerprints: {fingerprint},
        enabled: () => on,
      );
      final other = utf8.encode('other');
      expect(pin.accepts(derCertificate: other, host: 'a.test'), isFalse);
      on = false;
      expect(pin.accepts(derCertificate: other, host: 'a.test'), isTrue);
      on = true;
      expect(pin.accepts(derCertificate: other, host: 'a.test'), isFalse);
    });

    test('host outside allowedHosts is not pinned', () {
      final pin = SslPinning(
        sha256Fingerprints: {fingerprint},
        allowedHosts: {'api.test'},
      );
      final other = utf8.encode('other');
      expect(pin.accepts(derCertificate: other, host: 'cdn.test'), isTrue);
      expect(pin.accepts(derCertificate: other, host: 'api.test'), isFalse);
    });

    test('empty fingerprint set throws ArgumentError', () {
      expect(
        () => SslPinning(sha256Fingerprints: {}),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('applyTo throws StateError for a non-IO adapter', () {
      final dio = Dio()..httpClientAdapter = _FakeAdapter();
      final pin = SslPinning(sha256Fingerprints: {fingerprint});
      expect(() => pin.applyTo(dio), throwsA(isA<StateError>()));
    });

    // Fixture cert (test/fixtures/localhost_cert.pem) is valid for 397 days
    // because macOS rejects longer-lived leaf certs even when explicitly
    // trusted. Regenerate when it expires:
    //   openssl req -x509 -newkey rsa:2048 -nodes -days 397 -subj /CN=localhost \
    //     -keyout localhost_key.pem -out localhost_cert.pem \
    //     -addext subjectAltName=DNS:localhost,IP:127.0.0.1 \
    //     -addext extendedKeyUsage=serverAuth -addext basicConstraints=critical,CA:TRUE
    group('integration', () {
      late HttpServer server;
      late String serverFingerprint;
      late Uri url;
      var handled = 0;

      setUp(() async {
        handled = 0;
        final cert = File('test/fixtures/localhost_cert.pem');
        final key = File('test/fixtures/localhost_key.pem');
        final b64 = cert
            .readAsStringSync()
            .split('\n')
            .where((l) => l.isNotEmpty && !l.startsWith('-----'))
            .join();
        serverFingerprint = sha256.convert(base64.decode(b64)).toString();

        final ctx = SecurityContext()
          ..useCertificateChain(cert.path)
          ..usePrivateKey(key.path);
        server = await HttpServer.bindSecure(
          InternetAddress.loopbackIPv4,
          0,
          ctx,
        );
        server.listen((req) {
          handled++;
          req.response
            ..write('ok')
            ..close();
        });
        url = Uri.parse('https://localhost:${server.port}/');
      });

      tearDown(() => server.close(force: true));

      Dio buildDio(SslPinning pin) {
        final dio = Dio();
        // The default adapter trusts the fixture cert via a normal chain.
        dio.httpClientAdapter = IOHttpClientAdapter(
          createHttpClient: () {
            final ctx = SecurityContext(withTrustedRoots: false)
              ..setTrustedCertificates('test/fixtures/localhost_cert.pem');
            return HttpClient(context: ctx);
          },
        );
        pin.applyTo(dio);
        return dio;
      }

      test('right fingerprint completes', () async {
        final dio = buildDio(
          SslPinning(sha256Fingerprints: {serverFingerprint}),
        );
        final res = await dio.getUri<String>(url);
        expect(res.data, 'ok');
        expect(handled, 1);
      });

      test(
        'wrong fingerprint is rejected in the handshake, before any request',
        () async {
          final dio = buildDio(SslPinning(sha256Fingerprints: {'00' * 32}));
          await expectLater(
            dio.postUri<String>(url, data: 'secret'),
            throwsA(
              isA<DioException>().having(
                (e) => e.type,
                'type',
                DioExceptionType.badCertificate,
              ),
            ),
          );
          expect(handled, 0);
        },
      );

      test('pinned host does not fall back to normal trust', () async {
        // Wrong pin, but the default adapter would trust this cert.
        final pin = SslPinning(sha256Fingerprints: {'00' * 32});
        final dio = buildDio(pin);
        final adapter = dio.httpClientAdapter as PinnedHttpClientAdapter;
        expect(adapter.defaultAdapter, isA<IOHttpClientAdapter>());
        expect(adapter.pinnedAdapter, isA<IOHttpClientAdapter>());
        await expectLater(
          dio.getUri<String>(url),
          throwsA(isA<DioException>()),
        );
        expect(handled, 0);
      });

      test('disabled pinning uses the default adapter', () async {
        final dio = buildDio(
          SslPinning(sha256Fingerprints: {'00' * 32}, enabled: () => false),
        );
        final res = await dio.getUri<String>(url);
        expect(res.data, 'ok');
        expect(handled, 1);
      });

      test('host outside allowedHosts uses the default adapter', () async {
        final dio = buildDio(
          SslPinning(
            sha256Fingerprints: {'00' * 32},
            allowedHosts: {'api.test'},
          ),
        );
        final res = await dio.getUri<String>(url);
        expect(res.data, 'ok');
        expect(handled, 1);
      });

      test('applyTo twice throws StateError', () {
        final pin = SslPinning(sha256Fingerprints: {'00' * 32});
        final dio = buildDio(pin);
        expect(() => pin.applyTo(dio), throwsA(isA<StateError>()));
      });
    });
  });
}

class _FakeAdapter implements HttpClientAdapter {
  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) => throw UnimplementedError();
}
