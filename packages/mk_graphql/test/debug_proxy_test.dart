import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mk_graphql/mk_graphql.dart';

class _RecordingClient implements HttpClient {
  String Function(Uri)? proxy;

  @override
  set findProxy(String Function(Uri url)? f) => proxy = f;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _NonIoAdapter implements HttpClientAdapter {
  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) => throw UnimplementedError();
}

void main() {
  tearDown(() => DebugProxy.isReleaseMode = null);

  final uri = Uri.parse('https://api.test/graphql');

  group('findProxy', () {
    test('enabled returns PROXY host:port', () {
      final p = DebugProxy(host: '10.0.2.2', port: 8000);
      expect(p.findProxy(uri), 'PROXY 10.0.2.2:8000');
    });

    test('disabled returns DIRECT', () {
      final p = DebugProxy(host: 'h', port: 1, enabled: () => false);
      expect(p.findProxy(uri), 'DIRECT');
    });

    test('enabled() is re-read per call', () {
      var on = false;
      final p = DebugProxy(host: 'h', port: 1, enabled: () => on);
      expect(p.findProxy(uri), 'DIRECT');
      on = true;
      expect(p.findProxy(uri), 'PROXY h:1');
    });

    test('release mode ignores enabled unless allowInRelease', () {
      DebugProxy.isReleaseMode = true;
      expect(DebugProxy(host: 'h', port: 1).findProxy(uri), 'DIRECT');
      expect(
        DebugProxy(host: 'h', port: 1, allowInRelease: true).findProxy(uri),
        'PROXY h:1',
      );
    });
  });

  group('validation', () {
    test('rejects blank host and bad ports', () {
      expect(() => DebugProxy(host: '  ', port: 80), throwsArgumentError);
      expect(() => DebugProxy(host: 'h', port: 0), throwsArgumentError);
      expect(() => DebugProxy(host: 'h', port: 65536), throwsArgumentError);
    });

    test('trims host', () {
      expect(DebugProxy(host: ' h ', port: 2).findProxy(uri), 'PROXY h:2');
    });
  });

  group('applyTo', () {
    test('sets findProxy and preserves pre-existing createHttpClient', () {
      final dio = Dio();
      final made = _RecordingClient();
      var calls = 0;
      (dio.httpClientAdapter as IOHttpClientAdapter).createHttpClient = () {
        calls++;
        return made;
      };
      DebugProxy(host: 'h', port: 9).applyTo(dio);
      final client =
          (dio.httpClientAdapter as IOHttpClientAdapter).createHttpClient!();
      expect(client, same(made));
      expect(calls, 1);
      expect(made.proxy!(uri), 'PROXY h:9');
    });

    test('creates a plain client when none was configured', () {
      final dio = Dio();
      DebugProxy(host: 'h', port: 9).applyTo(dio);
      final client =
          (dio.httpClientAdapter as IOHttpClientAdapter).createHttpClient!();
      expect(client, isA<HttpClient>());
      client.close(force: true);
    });

    test('pinned then proxy: both inner adapters get findProxy', () {
      final dio = Dio();
      final original = _RecordingClient();
      (dio.httpClientAdapter as IOHttpClientAdapter).createHttpClient = () =>
          original;
      SslPinning(sha256Fingerprints: {'a' * 64}).applyTo(dio);
      DebugProxy(host: 'h', port: 9).applyTo(dio);
      final adapter = dio.httpClientAdapter as PinnedHttpClientAdapter;
      final def = adapter.defaultAdapter.createHttpClient!();
      expect(def, same(original));
      expect(original.proxy!(uri), 'PROXY h:9');
      final pinned = adapter.pinnedAdapter.createHttpClient!();
      expect(pinned, isA<HttpClient>());
      pinned.close(force: true);
    });

    test('throws StateError for a non-IO adapter', () {
      final dio = Dio()..httpClientAdapter = _NonIoAdapter();
      expect(
        () => DebugProxy(host: 'h', port: 9).applyTo(dio),
        throwsStateError,
      );
    });
  });
}
