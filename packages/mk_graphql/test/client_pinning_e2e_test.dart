import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mk_graphql/mk_graphql.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

// Fixture cert/key are TEST-ONLY; see test/fixtures/README.md.
class _Req extends GraphQLRequest<Map<String, dynamic>, Map<String, dynamic>> {
  _Req({super.headers});

  @override
  Map<String, dynamic> get variables => const {};

  @override
  String get document => 'query Q { ok }';

  @override
  String get operationName => 'Q';

  @override
  Map<String, dynamic> toJsonVars(Map<String, dynamic> vars) => vars;

  @override
  Map<String, dynamic> parseData(Map<String, dynamic> json) => json;

  @override
  _Req copyWithRequest({
    Map<String, dynamic>? variables,
    FetchPolicy? fetchPolicy,
    ErrorPolicy? errorPolicy,
    Map<String, String>? headers,
    CancelToken? cancelToken,
    Map<String, dynamic>? optimisticResponse,
  }) => _Req(headers: headers ?? this.headers);
}

void main() {
  // TokenStorage needs in-memory platforms (same setup as client_test.dart).
  SharedPreferencesAsyncPlatform.instance =
      InMemorySharedPreferencesAsync.empty();
  setUpAll(() async {
    FlutterSecureStorage.setMockInitialValues({});
    await TokenStorage.init();
  });

  late HttpServer server;
  late String serverFingerprint;
  var handled = 0;
  final authHeaders = <String?>[];

  setUp(() async {
    GraphQLClient.resetAuthStateForTesting();
    FlutterSecureStorage.setMockInitialValues({});
    await TokenStorage.i.saveToken(
      TokenPair(accessToken: 'secret-token', refreshToken: 'r'),
    );
    handled = 0;
    authHeaders.clear();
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
      handled++;
      authHeaders.add(req.headers.value('authorization'));
      await req.drain<void>();
      req.response
        ..headers.contentType = ContentType.json
        ..write(
          jsonEncode({
            'data': {'ok': 1},
          }),
        )
        ..close();
    });
  });

  tearDown(() => server.close(force: true));

  // A plain Dio that would happily talk to the fixture server on its own.
  Dio trustingDio() => Dio()
    ..httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () => HttpClient(
        context: SecurityContext(withTrustedRoots: false)
          ..setTrustedCertificates('test/fixtures/localhost_cert.pem'),
      ),
    );

  GraphQLClient clientWith(Set<String> fingerprints) => GraphQLClient(
    url: 'https://localhost:${server.port}/graphql',
    dio: trustingDio(),
    addTypename: false,
    sslPinning: SslPinning(sha256Fingerprints: fingerprints),
    // Builds AuthLink, the token-bearing path: it reads the stored access
    // token and sends `Authorization: Bearer secret-token`.
    accessTokenHeader: (token) => {'Authorization': 'Bearer $token'},
  );

  test('wrong fingerprint: the query fails and the server never sees it', () {
    final client = clientWith({'00' * 32});
    return expectLater(
      client.future(_Req()),
      throwsA(isA<CertificateException>()),
    ).then((_) {
      expect(handled, 0);
      expect(authHeaders, isEmpty);
    });
  });

  test('matching fingerprint (control): the same setup succeeds', () async {
    final client = clientWith({serverFingerprint});
    final data = await client.future(_Req());
    expect(data['ok'], 1);
    expect(handled, 1);
    expect(authHeaders.single, 'Bearer secret-token');
  });

  test('fixture certificate has at least 60 days of validity left', () async {
    // Fails well before the fixture expires so it can be regenerated
    // (see test/fixtures/README.md) instead of breaking CI on the day.
    DateTime? notAfter;
    final client = HttpClient(context: SecurityContext(withTrustedRoots: false))
      ..badCertificateCallback = (cert, host, port) {
        notAfter = cert.endValidity;
        return true;
      };
    try {
      final req = await client.getUrl(
        Uri.parse('https://localhost:${server.port}/'),
      );
      await (await req.close()).drain<void>();
    } finally {
      client.close(force: true);
    }
    expect(notAfter, isNotNull);
    final daysLeft = notAfter!.difference(DateTime.now()).inDays;
    expect(
      daysLeft,
      greaterThanOrEqualTo(60),
      reason:
          'test/fixtures/localhost_cert.pem expires $notAfter ($daysLeft days '
          'left). Regenerate it with the command in test/fixtures/README.md.',
    );
  });
}
