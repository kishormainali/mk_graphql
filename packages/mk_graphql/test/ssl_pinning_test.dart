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

    test('host normalization trims whitespace and trailing dot', () {
      final pin = SslPinning(
        sha256Fingerprints: {fingerprint},
        allowedHosts: {' API.test. '},
      );
      final other = utf8.encode('other');
      expect(pin.accepts(derCertificate: other, host: 'api.test'), isFalse);
      expect(pin.accepts(derCertificate: other, host: 'Api.Test.'), isFalse);
      expect(pin.accepts(derCertificate: other, host: 'cdn.test'), isTrue);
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

    // Fixture cert/key are TEST-ONLY; see test/fixtures/README.md (expires
    // 2028-01-03, with a regeneration command).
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

      test(
        'cleartext http to a pinned host fails closed, nothing sent',
        () async {
          final plain = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          addTearDown(() => plain.close(force: true));
          var plainHandled = 0;
          plain.listen((req) {
            plainHandled++;
            req.response.close();
          });
          final dio = buildDio(
            SslPinning(sha256Fingerprints: {serverFingerprint}),
          );
          await expectLater(
            dio.getUri<String>(Uri.parse('http://localhost:${plain.port}/')),
            throwsA(
              isA<DioException>().having(
                (e) => e.type,
                'type',
                DioExceptionType.badCertificate,
              ),
            ),
          );
          expect(plainHandled, 0);

          // Not pinned (disabled): cleartext still goes through the default route.
          final off = buildDio(
            SslPinning(
              sha256Fingerprints: {serverFingerprint},
              enabled: () => false,
            ),
          );
          await off.getUri<String>(
            Uri.parse('http://localhost:${plain.port}/'),
          );
          expect(plainHandled, 1);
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

      Future<HttpServer> startRedirector(String location) async {
        final cert = File('test/fixtures/localhost_cert.pem');
        final key = File('test/fixtures/localhost_key.pem');
        final ctx = SecurityContext()
          ..useCertificateChain(cert.path)
          ..usePrivateKey(key.path);
        final redirector = await HttpServer.bindSecure(
          InternetAddress.loopbackIPv4,
          0,
          ctx,
        );
        addTearDown(() => redirector.close(force: true));
        redirector.listen((req) {
          req.response
            ..statusCode = 302
            ..headers.set('location', location)
            ..close();
        });
        return redirector;
      }

      test(
        'redirects are not followed on a pinned host (other host)',
        () async {
          final redirector = await startRedirector(
            'https://127.0.0.1:${server.port}/',
          );
          final dio = buildDio(
            SslPinning(
              sha256Fingerprints: {serverFingerprint},
              allowedHosts: {'localhost'},
            ),
          );
          await expectLater(
            dio.getUri<String>(
              Uri.parse('https://localhost:${redirector.port}/'),
            ),
            throwsA(
              isA<DioException>().having(
                (e) => e.response?.statusCode,
                'statusCode',
                302,
              ),
            ),
          );
          expect(handled, 0);
        },
      );

      test('https->http redirect on a pinned host is not followed', () async {
        var cleartextHits = 0;
        final plain = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => plain.close(force: true));
        plain.listen((req) {
          cleartextHits++;
          req.response
            ..write('leaked')
            ..close();
        });
        final redirector = await startRedirector(
          'http://127.0.0.1:${plain.port}/',
        );
        final dio = buildDio(
          SslPinning(
            sha256Fingerprints: {serverFingerprint},
            allowedHosts: {'localhost'},
          ),
        );
        await expectLater(
          dio.postUri<String>(
            Uri.parse('https://localhost:${redirector.port}/'),
            data: 'secret',
            options: Options(headers: {'Authorization': 'Bearer t'}),
          ),
          throwsA(
            isA<DioException>().having(
              (e) => e.response?.statusCode,
              'statusCode',
              302,
            ),
          ),
        );
        expect(cleartextHits, 0);
      });

      test('caller options are not mutated by the pinned route', () async {
        final dio = buildDio(
          SslPinning(sha256Fingerprints: {serverFingerprint}),
        );
        final options = Options(followRedirects: true);
        await dio.getUri<String>(url, options: options);
        expect(options.followRedirects, isTrue);
      });

      test(
        'unpinned route (pinning disabled) still follows redirects',
        () async {
          final redirector = await startRedirector(
            'https://localhost:${server.port}/',
          );
          final dio = buildDio(
            SslPinning(sha256Fingerprints: {'00' * 32}, enabled: () => false),
          );
          final res = await dio.getUri<String>(
            Uri.parse('https://localhost:${redirector.port}/'),
          );
          expect(res.data, 'ok');
          expect(handled, 1);
        },
      );

      test('createPinnedHttpClient rejects out-of-scope hosts', () async {
        final pin = SslPinning(
          sha256Fingerprints: {serverFingerprint},
          allowedHosts: {'other.test'},
        );
        final client = pin.createPinnedHttpClient();
        addTearDown(() => client.close(force: true));
        // Correct fingerprint and otherwise valid cert, but host not in scope.
        await expectLater(
          client.getUrl(Uri.parse('https://localhost:${server.port}/')),
          throwsA(isA<HandshakeException>()),
        );
        expect(handled, 0);
      });

      test('createPinnedHttpClient ignores enabled()', () async {
        final pin = SslPinning(
          sha256Fingerprints: {'00' * 32},
          enabled: () => false,
        );
        final client = pin.createPinnedHttpClient();
        addTearDown(() => client.close(force: true));
        await expectLater(
          client.getUrl(url),
          throwsA(isA<HandshakeException>()),
        );
        expect(handled, 0);
      });

      test('configurePinnedClient is applied to the pinned client', () async {
        var calls = 0;
        final dio = Dio()..httpClientAdapter = IOHttpClientAdapter();
        SslPinning(sha256Fingerprints: {serverFingerprint}).applyTo(
          dio,
          configurePinnedClient: (c) {
            calls++;
            // Observable change: reject every certificate on this client.
            c.badCertificateCallback = (_, _, _) => false;
          },
        );
        await expectLater(
          dio.getUri<String>(url),
          throwsA(isA<DioException>()),
        );
        expect(calls, 1);
        expect(handled, 0);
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
