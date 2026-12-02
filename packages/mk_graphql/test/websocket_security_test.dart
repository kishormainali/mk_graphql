import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gql/language.dart';
import 'package:gql_exec/gql_exec.dart';
import 'package:mk_graphql/mk_graphql.dart';
import 'package:mk_graphql/src/link/transport/websocket_connector.dart';
import 'package:mk_graphql/src/link/transport/websocket_connector_stub.dart'
    as web_stub;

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

  group('redirects on the pinned route', () {
    test('a 302 to http:// is not followed in cleartext', () async {
      var cleartextHits = 0;
      final plain = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => plain.close(force: true));
      plain.listen((req) {
        cleartextHits++;
        req.response.close();
      });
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
          ..headers.set('location', 'http://127.0.0.1:${plain.port}/graphql')
          ..close();
      });
      final pin = SslPinning(sha256Fingerprints: {serverFingerprint});
      final c = connectWebSocket(
        Uri.parse('wss://localhost:${redirector.port}/graphql'),
        protocols: ['graphql-transport-ws'],
        sslPinning: pin,
      );
      await expectLater(c.channel.ready, throwsA(anything));
      c.release();
      expect(cleartextHits, 0);
    });
  });

  group('cleartext and web fail closed', () {
    test('ws:// to an enabled, in-scope pinned host throws StateError', () {
      final pin = SslPinning(sha256Fingerprints: {serverFingerprint});
      expect(
        () => connectWebSocket(
          Uri.parse('ws://localhost:${server.port}/graphql'),
          sslPinning: pin,
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('cleartext'),
          ),
        ),
      );
      expect(upgrades, 0);
    });

    test('ws:// is allowed when pinning is disabled or host not in scope', () {
      final off = SslPinning(
        sha256Fingerprints: {serverFingerprint},
        enabled: () => false,
      );
      final scoped = SslPinning(
        sha256Fingerprints: {serverFingerprint},
        allowedHosts: {'other.test'},
      );
      for (final pin in [off, scoped]) {
        final c = connectWebSocket(
          Uri.parse('ws://localhost:1/graphql'),
          sslPinning: pin,
        );
        c.channel.ready.ignore();
        c.channel.sink.close();
        c.release();
      }
    });

    test('web stub throws UnsupportedError for pinning or proxy', () {
      final uri = Uri.parse('wss://localhost/graphql');
      expect(
        () => web_stub.connectWebSocket(
          uri,
          sslPinning: SslPinning(sha256Fingerprints: {'00' * 32}),
        ),
        throwsUnsupportedError,
      );
      expect(
        () => web_stub.connectWebSocket(
          uri,
          debugProxy: DebugProxy(host: '127.0.0.1', port: 8888),
        ),
        throwsUnsupportedError,
      );
    });
  });

  group('GraphQLClient wiring', () {
    void trustFixtureByDefault() => SecurityContext.defaultContext
        .setTrustedCertificates('test/fixtures/localhost_cert.pem');

    test('wsUrl is pinned: wrong pin errors the stream, no upgrade', () async {
      // Default trust accepts the fixture, so only pinning can make this fail.
      trustFixtureByDefault();
      final client = GraphQLClient(
        url: 'https://localhost:${server.port}/graphql',
        wsUrl: 'wss://localhost:${server.port}/graphql',
        sslPinning: SslPinning(sha256Fingerprints: {'00' * 32}),
        addTypename: false,
      );
      addTearDown(client.dispose);
      await expectLater(
        client.stream(_SubReq()).first.timeout(const Duration(seconds: 5)),
        throwsA(anything),
      );
      expect(upgrades, 0);
    });

    test('narrowing includes the ws host when it differs from url', () async {
      trustFixtureByDefault();
      // url host and wsUrl host are different aliases of the same server.
      final wrong = GraphQLClient(
        url: 'https://localhost:${server.port}/graphql',
        wsUrl: 'wss://127.0.0.1:${server.port}/graphql',
        sslPinning: SslPinning(sha256Fingerprints: {'00' * 32}),
        addTypename: false,
      );
      addTearDown(wrong.dispose);
      await expectLater(
        wrong.stream(_SubReq()).first.timeout(const Duration(seconds: 5)),
        throwsA(anything),
      );
      expect(upgrades, 0);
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
      // Released on the error itself, not only at dispose, because
      // autoReconnect: false leaves nothing else to do it.
      expect(await allClosed(), isTrue);
      await s.cancel();
      await link.dispose();
      expect(await allClosed(), isTrue);
    });
  });
}

class _SubReq
    extends GraphQLRequest<Map<String, dynamic>, Map<String, dynamic>> {
  @override
  Map<String, dynamic> get variables => const {};

  @override
  String get document => 'subscription Sub { s }';

  @override
  String get operationName => 'Sub';

  @override
  Map<String, dynamic> toJsonVars(Map<String, dynamic> vars) => vars;

  @override
  Map<String, dynamic> parseData(Map<String, dynamic> json) => json;

  @override
  _SubReq copyWithRequest({
    Map<String, dynamic>? variables,
    FetchPolicy? fetchPolicy,
    ErrorPolicy? errorPolicy,
    Map<String, String>? headers,
    CancelToken? cancelToken,
    Map<String, dynamic>? optimisticResponse,
  }) => _SubReq();
}
