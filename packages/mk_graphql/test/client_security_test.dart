import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mk_graphql/mk_graphql.dart';

void main() {
  final der = utf8.encode('synthetic-certificate');
  final otherDer = utf8.encode('some-other-certificate');
  final fingerprint = sha256.convert(der).toString();

  SslPinning pinning({Set<String>? allowedHosts}) =>
      SslPinning(sha256Fingerprints: {fingerprint}, allowedHosts: allowedHosts);

  tearDown(() => GraphQLClient.debugIsWeb = null);

  test('sslPinning is applied to the supplied Dio', () {
    final dio = Dio();
    GraphQLClient(
      url: 'https://api.test/graphql',
      dio: dio,
      sslPinning: pinning(),
    );
    expect(dio.httpClientAdapter, isA<PinnedHttpClientAdapter>());
  });

  test('debugProxy is applied to the supplied Dio', () {
    final dio = Dio();
    final adapter = dio.httpClientAdapter as IOHttpClientAdapter;
    expect(adapter.createHttpClient, isNull);
    GraphQLClient(
      url: 'https://api.test/graphql',
      dio: dio,
      debugProxy: DebugProxy(host: '10.0.2.2', port: 8000),
    );
    expect(identical(dio.httpClientAdapter, adapter), isTrue);
    expect(adapter.createHttpClient, isNotNull);
  });

  test('both can be applied together', () {
    final dio = Dio();
    GraphQLClient(
      url: 'https://api.test/graphql',
      dio: dio,
      sslPinning: pinning(),
      debugProxy: DebugProxy(host: '10.0.2.2', port: 8000),
    );
    final adapter = dio.httpClientAdapter as PinnedHttpClientAdapter;
    expect(adapter.defaultAdapter.createHttpClient, isNotNull);
    expect(adapter.pinnedAdapter.createHttpClient, isNotNull);
  });

  test('client created without either leaves the Dio adapter untouched', () {
    final dio = Dio();
    final adapter = dio.httpClientAdapter;
    GraphQLClient(url: 'https://api.test/graphql', dio: dio);
    expect(identical(dio.httpClientAdapter, adapter), isTrue);
    expect((adapter as IOHttpClientAdapter).createHttpClient, isNull);
  });

  test('create forwards sslPinning and debugProxy', () async {
    final dio = Dio();
    await GraphQLClient.create(
      url: 'https://api.test/graphql',
      dio: dio,
      sslPinning: pinning(),
      debugProxy: DebugProxy(host: '10.0.2.2', port: 8000),
    );
    final adapter = dio.httpClientAdapter as PinnedHttpClientAdapter;
    expect(adapter.pinnedAdapter.createHttpClient, isNotNull);
  });

  test('sslPinning on an already pinned Dio throws StateError', () {
    final dio = Dio();
    pinning().applyTo(dio);
    expect(
      () => GraphQLClient(
        url: 'https://api.test/graphql',
        dio: dio,
        sslPinning: pinning(),
      ),
      throwsStateError,
    );
  });

  group('allowedHosts derivation', () {
    SslPinning applied(Dio dio) =>
        (dio.httpClientAdapter as PinnedHttpClientAdapter).pinning;

    test('null allowedHosts pins only hosts of url/wsUrl/sseUrl', () {
      final dio = Dio();
      GraphQLClient(
        url: 'https://api.test/graphql',
        wsUrl: 'wss://ws.test/graphql',
        sseUrl: 'https://sse.test/graphql',
        dio: dio,
        sslPinning: pinning(),
      );
      final p = applied(dio);
      for (final host in ['api.test', 'ws.test', 'sse.test']) {
        expect(p.accepts(derCertificate: otherDer, host: host), isFalse);
        expect(p.accepts(derCertificate: der, host: host), isTrue);
      }
      expect(
        p.accepts(derCertificate: otherDer, host: 'unrelated.test'),
        isTrue,
      );
    });

    test('omits null wsUrl and sseUrl', () {
      final dio = Dio();
      GraphQLClient(
        url: 'https://api.test/graphql',
        dio: dio,
        sslPinning: pinning(),
      );
      final p = applied(dio);
      expect(p.accepts(derCertificate: otherDer, host: 'api.test'), isFalse);
      expect(p.accepts(derCertificate: otherDer, host: 'ws.test'), isTrue);
    });

    test('explicit allowedHosts is used as given', () {
      final dio = Dio();
      GraphQLClient(
        url: 'https://api.test/graphql',
        dio: dio,
        wsUrl: 'wss://ws.test/graphql',
        sslPinning: pinning(allowedHosts: {'ws.test', 'only.test'}),
      );
      final p = applied(dio);
      expect(p.accepts(derCertificate: otherDer, host: 'only.test'), isFalse);
      expect(p.accepts(derCertificate: otherDer, host: 'ws.test'), isFalse);
      // Partial overlap is legal: api.test is simply not pinned.
      expect(p.accepts(derCertificate: otherDer, host: 'api.test'), isTrue);
    });

    group('explicit allowedHosts matching no endpoint host', () {
      GraphQLClient build(Set<String> hosts, {Dio? dio}) => GraphQLClient(
        url: 'https://api.test/graphql',
        wsUrl: 'wss://ws.test/graphql',
        dio: dio,
        sslPinning: pinning(allowedHosts: hosts),
      );

      test('typo throws ArgumentError naming both sides', () {
        final dio = Dio();
        final adapter = dio.httpClientAdapter;
        expect(
          () => build({'api.tset'}, dio: dio),
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.toString(),
              'message',
              allOf(contains('api.tset'), contains('api.test')),
            ),
          ),
        );
        // Validated before the supplied Dio is mutated.
        expect(identical(dio.httpClientAdapter, adapter), isTrue);
      });

      test('host with port throws', () {
        expect(() => build({'api.test:443'}), throwsArgumentError);
      });

      test('normalization (case, trailing dot) still matches', () {
        expect(() => build({' API.Test. '}), returnsNormally);
      });

      test('partial overlap is allowed', () {
        expect(() => build({'api.test', 'unrelated.test'}), returnsNormally);
      });

      test('create throws too', () async {
        await expectLater(
          GraphQLClient.create(
            url: 'https://api.test/graphql',
            sslPinning: pinning(allowedHosts: {'nope.test'}),
          ),
          throwsArgumentError,
        );
      });
    });

    test('derivation keeps enabled switch and fingerprints', () {
      var on = true;
      final dio = Dio();
      GraphQLClient(
        url: 'https://api.test/graphql',
        dio: dio,
        sslPinning: SslPinning(
          sha256Fingerprints: {fingerprint},
          enabled: () => on,
        ),
      );
      final p = applied(dio);
      expect(p.accepts(derCertificate: der, host: 'api.test'), isTrue);
      on = false;
      expect(p.accepts(derCertificate: otherDer, host: 'api.test'), isTrue);
    });

    test('withAllowedHosts returns a copy and leaves the original', () {
      final original = pinning();
      final copy = original.withAllowedHosts({'A.test.'});
      expect(copy.accepts(derCertificate: otherDer, host: 'a.test'), isFalse);
      expect(
        original.accepts(derCertificate: otherDer, host: 'b.test'),
        isFalse,
      );
      expect(copy.accepts(derCertificate: otherDer, host: 'b.test'), isTrue);
    });
  });

  group('web', () {
    test('sslPinning throws UnsupportedError on web', () {
      GraphQLClient.debugIsWeb = true;
      expect(
        () => GraphQLClient(
          url: 'https://api.test/graphql',
          sslPinning: pinning(),
        ),
        throwsUnsupportedError,
      );
    });

    test('debugProxy throws UnsupportedError on web', () {
      GraphQLClient.debugIsWeb = true;
      expect(
        () => GraphQLClient(
          url: 'https://api.test/graphql',
          debugProxy: DebugProxy(host: '10.0.2.2', port: 8000),
        ),
        throwsUnsupportedError,
      );
    });

    test('no options configured works on web', () {
      GraphQLClient.debugIsWeb = true;
      expect(
        () => GraphQLClient(url: 'https://api.test/graphql', dio: Dio()),
        returnsNormally,
      );
    });
  });
}
