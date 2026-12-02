import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gql/language.dart';
import 'package:gql_exec/gql_exec.dart';
import 'package:mk_graphql/mk_graphql.dart';
import 'package:mk_graphql/src/link/transport/websocket_connector.dart';

// Fixture cert/key are TEST-ONLY; see test/fixtures/README.md.
void main() {
  late HttpServer server;
  late String serverFingerprint;
  late Uri uri;
  var upgrades = 0;
  final sockets = <WebSocket>[];

  setUp(() async {
    upgrades = 0;
    sockets.clear();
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
    server = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, ctx);
    server.listen((req) async {
      final socket = await WebSocketTransformer.upgrade(
        req,
        protocolSelector: (p) => p.first,
      );
      upgrades++;
      sockets.add(socket);
      socket.listen((m) {
        final msg = jsonDecode(m as String);
        if (msg is Map && msg['type'] == 'connection_init') {
          socket.add(jsonEncode({'type': 'connection_ack'}));
        } else {
          socket.add('echo:$m');
        }
      });
    }, onError: (_) {});
    uri = Uri.parse('wss://localhost:${server.port}/graphql');
  });

  tearDown(() => server.close(force: true));

  Future<String> roundTrip(WebSocketConnection c) async {
    await c.channel.ready;
    c.channel.sink.add('"hi"');
    final first = await c.channel.stream.first.timeout(
      const Duration(seconds: 5),
    );
    await c.channel.sink.close();
    c.release();
    return first as String;
  }

  group('connectWebSocket pinning', () {
    test('right pin connects and a message round-trips', () async {
      final pin = SslPinning(sha256Fingerprints: {serverFingerprint});
      final c = connectWebSocket(
        uri,
        protocols: ['graphql-transport-ws'],
        sslPinning: pin,
      );
      expect(await roundTrip(c), 'echo:"hi"');
      expect(upgrades, 1);
    });

    test('wrong pin fails closed; the server never upgrades', () async {
      final pin = SslPinning(sha256Fingerprints: {'00' * 32});
      final c = connectWebSocket(
        uri,
        protocols: ['graphql-transport-ws'],
        sslPinning: pin,
      );
      await expectLater(c.channel.ready, throwsA(anything));
      c.release();
      expect(upgrades, 0);
    });

    test('pinning disabled via enabled() uses default trust', () async {
      // The default (non-pinned) client trusts the fixture through the
      // process-wide default context.
      SecurityContext.defaultContext.setTrustedCertificates(
        'test/fixtures/localhost_cert.pem',
      );
      final pin = SslPinning(
        sha256Fingerprints: {'00' * 32},
        enabled: () => false,
      );
      final c = connectWebSocket(
        uri,
        protocols: ['graphql-transport-ws'],
        sslPinning: pin,
      );
      expect(await roundTrip(c), 'echo:"hi"');
      expect(upgrades, 1);
    });

    test('host outside the pin scope is not pinned', () async {
      SecurityContext.defaultContext.setTrustedCertificates(
        'test/fixtures/localhost_cert.pem',
      );
      final pin = SslPinning(
        sha256Fingerprints: {'00' * 32},
        allowedHosts: {'other.test'},
      );
      final c = connectWebSocket(
        uri,
        protocols: ['graphql-transport-ws'],
        sslPinning: pin,
      );
      expect(await roundTrip(c), 'echo:"hi"');
    });
  });

  group('connectWebSocket debug proxy', () {
    late ServerSocket proxy;
    late Future<String> firstLine;

    setUp(() async {
      proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final line = Completer<String>();
      firstLine = line.future;
      proxy.listen((s) {
        final buf = StringBuffer();
        s.listen((d) {
          buf.write(latin1.decode(d));
          final text = buf.toString();
          if (text.contains('\r\n') && !line.isCompleted) {
            line.complete(text.split('\r\n').first);
            s.destroy();
          }
        }, onError: (_) {});
      });
    });

    tearDown(() => proxy.close());

    for (final pinned in [false, true]) {
      test('CONNECT reaches the proxy (pinned: $pinned)', () async {
        final c = connectWebSocket(
          uri,
          protocols: ['graphql-transport-ws'],
          sslPinning: pinned
              ? SslPinning(sha256Fingerprints: {serverFingerprint})
              : null,
          debugProxy: DebugProxy(host: '127.0.0.1', port: proxy.port),
        );
        await expectLater(c.channel.ready, throwsA(anything));
        c.release();
        expect(
          await firstLine.timeout(const Duration(seconds: 5)),
          startsWith('CONNECT localhost:${server.port}'),
        );
        expect(upgrades, 0);
      });
    }
  });

  group('WebSocketLink client lifecycle', () {
    final created = <HttpClient>[];
    setUp(() {
      created.clear();
      WebSocketLink.onClientCreated = (c) => created.add(c as HttpClient);
    });
    tearDown(() => WebSocketLink.onClientCreated = null);

    // A closed HttpClient refuses new requests with a StateError; an open one
    // attempts the connection (port 1 is refused).
    Future<bool> isClosed(HttpClient c) async {
      try {
        await c.getUrl(Uri.parse('https://localhost:1/'));
        return false;
      } on StateError {
        return true;
      } on SocketException {
        return false;
      }
    }

    Future<bool> allClosed() async {
      for (final c in created) {
        if (!await isClosed(c)) return false;
      }
      return true;
    }

    Request sub() => Request(
      operation: Operation(
        document: parseString('subscription S { s }'),
        operationName: 'S',
      ),
    );

    test('pinned link connects, and each client is closed (reconnect, '
        'dispose)', () async {
      final link = WebSocketLink(
        uri.toString(),
        sslPinning: SslPinning(sha256Fingerprints: {serverFingerprint}),
        reconnectInterval: const Duration(milliseconds: 20),
        reconnectJitter: 0,
        pingInterval: null,
        payloadCheckInterval: null,
      );
      final s = link.request(sub()).listen((_) {}, onError: (_) {});
      Future<void> until(FutureOr<bool> Function() c) async {
        final end = DateTime.now().add(const Duration(seconds: 5));
        while (!await c() && DateTime.now().isBefore(end)) {
          await Future.delayed(const Duration(milliseconds: 10));
        }
      }

      await until(() => upgrades == 1 && created.length == 1);
      expect(upgrades, 1);
      expect(await isClosed(created[0]), isFalse);

      // Server drops the socket: the link reconnects on a fresh client and
      // the old one is closed.
      await sockets.single.close();
      await until(() => isClosed(created[0]));
      expect(await isClosed(created[0]), isTrue);
      await until(() => upgrades == 2 && created.length == 2);
      expect(created.length, 2);
      expect(await isClosed(created[1]), isFalse);

      await s.cancel();
      await link.dispose();
      expect(await allClosed(), isTrue);
    });

    test('wrong pin: link never reaches the server, client closed', () async {
      final link = WebSocketLink(
        uri.toString(),
        sslPinning: SslPinning(sha256Fingerprints: {'00' * 32}),
        autoReconnect: false,
        pingInterval: null,
        payloadCheckInterval: null,
      );
      final errors = <Object>[];
      final s = link.request(sub()).listen((_) {}, onError: errors.add);
      final end = DateTime.now().add(const Duration(seconds: 5));
      while (errors.isEmpty && DateTime.now().isBefore(end)) {
        await Future.delayed(const Duration(milliseconds: 10));
      }
      expect(errors, isNotEmpty);
      expect(upgrades, 0);
      await s.cancel();
      await link.dispose();
      expect(await allClosed(), isTrue);
    });
  });
}
