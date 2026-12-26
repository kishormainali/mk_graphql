import 'dart:async';

import 'package:dio/dio.dart' hide Response;
import 'package:gql_exec/gql_exec.dart';
import 'package:gql_link/gql_link.dart';

import 'package:token_storage/token_storage.dart';
import '../../client/client.dart';
import '../../core/error.dart' hide GraphQLError;
import '../logging/logger.dart';
import '../transport/dio_link.dart';
import 'auth_types.dart';
import 'refresh_header_link.dart';

export 'auth_types.dart';

/// Refresh state that [AuthLink]s coordinate through: the in-flight refresh,
/// and the result of the last successful one.
///
/// Each [AuthLink] has its own by default. Links that refresh the *same*
/// session (e.g. several clients sharing one token storage) must share one,
/// otherwise each would refresh independently with the same refresh token.
class RefreshCoordinator {
  /// Concurrent-refresh lock.
  Future<Map<String, String>?>? ongoing;

  /// Incremented each time a refresh succeeds. A request remembers the value
  /// from when it was sent, so a 401 that arrives after a refresh has since
  /// completed (the request carried the pre-refresh token) can retry with
  /// [lastHeaders] instead of rotating the refresh token again — a second
  /// rotation with servers that revoke reused/superseded refresh tokens
  /// surfaces as "refresh token already revoked".
  int generation = 0;

  /// Headers returned by the most recent successful refresh.
  Map<String, String>? lastHeaders;
}

/// {@template auth_link}
/// A [Link] that injects authentication headers into every request.
///
/// If the server responds with an unauthorized error and [onTokenRefresh] is
/// provided, it will attempt to refresh the token via [_refreshClient] and retry
/// the request once. If the refresh fails, [onRevokeToken] and all registered
/// [_revokeTokenListeners] are called. If the server could not be reached, the
/// session is kept and the request fails with that error instead.
///
/// Optionally provide [isTokenExpired] to proactively refresh the token before
/// sending the request.
/// {@endtemplate}
class AuthLink extends Link {
  /// {@macro auth_link}
  AuthLink({
    required this.url,
    Dio? dio,
    this.accessTokenHeader,
    this.refreshTokenHeader,
    this.isTokenExpired,
    this.isUnauthorized,
    this.onTokenRefresh,
    this.onRevokeToken,
    this.defaultHeaders = const {},
    this.refreshTimeout,
    RefreshCoordinator? refreshCoordinator,
  }) : _coordinator = refreshCoordinator ?? RefreshCoordinator(),
       _ownedDio = dio == null ? Dio() : null {
    final dioLink = DioLink(
      url,
      client: dio ?? _ownedDio!,
      defaultHeaders: defaultHeaders,
    );
    _refreshClient = GraphQLClient.fromLink(
      refreshTokenHeader != null
          ? Link.from([RefreshHeaderLink(refreshTokenHeader!), dioLink])
          : dioLink,
    );
  }

  /// The GraphQL endpoint URL — also used for token refresh requests.
  final String url;

  /// Default HTTP headers for the internal refresh client's requests — the
  /// same ones the app's terminating link sends, so a token refresh reaches
  /// the server looking like any other request from this client.
  final Map<String, String> defaultHeaders;

  /// Callback that returns the current auth headers built from the access
  /// token (e.g. `Authorization`) — attached to every normal outgoing
  /// request.
  final TokenHeaderCallback? accessTokenHeader;

  /// Callback that returns headers built from the refresh token (e.g.
  /// `Authorization`) — when provided, attached to every request sent
  /// through [_refreshClient] instead of [accessTokenHeader].
  final TokenHeaderCallback? refreshTokenHeader;

  /// Optional callback to check whether the current token is expired.
  final IsTokenExpiredCallback? isTokenExpired;

  /// Optional override for classifying a possibly-unauthorized response.
  /// Falls back to [_defaultClassify]'s built-in convention when omitted.
  final IsUnauthorizedCallback? isUnauthorized;

  /// Callback to perform token refresh.
  final OnRefreshCallback? onTokenRefresh;

  /// Bounds how long a single [onTokenRefresh] call may take before it's
  /// treated as a failed refresh (same outcome as it throwing: the session
  /// is revoked). `null` (the default) waits indefinitely, preserving prior
  /// behavior — set this when your refresh endpoint can hang, so a stuck
  /// request doesn't block every request queued behind
  /// the in-flight refresh forever.
  final Duration? refreshTimeout;

  /// Called when the token is revoked.
  final OnRevokeTokenCallback? onRevokeToken;

  /// Internal [GraphQLClient] (no auth link) used exclusively for refresh requests.
  late final GraphQLClient _refreshClient;

  /// The [Dio] this [AuthLink] created for itself (no `dio:` argument was
  /// supplied) — closed by [dispose]. Null when the caller supplied their
  /// own [Dio], which stays theirs to close.
  final Dio? _ownedDio;

  final RefreshCoordinator _coordinator;

  // ---------------------------------------------------------------------------
  // Static revoke-token listener registry
  // ---------------------------------------------------------------------------

  static final List<void Function()> _revokeTokenListeners = [];

  static void registerRevokeTokenListener(void Function() listener) =>
      _revokeTokenListeners.add(listener);

  static void removeRevokeTokenListener(void Function() listener) =>
      _revokeTokenListeners.remove(listener);

  static void clearRevokeTokenListeners() => _revokeTokenListeners.clear();

  static void notifyRevokeToken() {
    for (final listener in List.of(_revokeTokenListeners)) {
      try {
        listener();
      } catch (_) {}
    }
  }

  // ---------------------------------------------------------------------------
  // gql_link.Link implementation
  // ---------------------------------------------------------------------------

  @override
  Stream<Response> request(Request req, [NextLink? forward]) async* {
    assert(forward != null, 'AuthLink cannot be a terminating link.');
    if (forward == null) {
      throw StateError('AuthLink cannot be a terminating link.');
    }

    // Generation this request is sent under — see [RefreshCoordinator.generation].
    final sentGeneration = _coordinator.generation;

    // 1. Build initial headers from the gql_exec context
    final contextHeaders =
        req.context.entry<HttpLinkHeaders>()?.headers ?? const {};
    var currentHeaders = Map<String, String>.from(contextHeaders);

    // 2. Current auth headers (proactively refreshing an expired token)
    final authHeaders = await resolveAuthHeaders();
    if (authHeaders != null) currentHeaders.addAll(authHeaders);

    if (currentHeaders.containsKey('Authorization')) {
      Logger.d('Auth header applied to request.', tag: 'AuthLink');
    }

    // Attach updated headers back into the gql_exec context
    final authReq = currentHeaders.isNotEmpty
        ? req.withContextEntry(HttpLinkHeaders(headers: currentHeaders))
        : req;

    // 3. Execute, watching for unauthorized responses both as a normal
    // GraphQL error payload (HTTP 200 + errors[].extensions.code) and as a
    // thrown ServerException (real HTTP 401/403 — e.g. DioLinkServerException,
    // which terminating links throw instead of yielding for non-2xx statuses).
    try {
      await for (final response in forward(authReq)) {
        if (onTokenRefresh != null) {
          switch (_classify(response: response)) {
            case AuthFailure.refresh:
              yield* _refreshAndRetry(
                req,
                contextHeaders,
                forward,
                sentGeneration,
                originalResponse: response,
              );
              return;
            case AuthFailure.revoke:
              _handleRevokeToken();
              yield response; // still surfaces the real GraphQL error
              return;
            case AuthFailure.none:
              break;
          }
        }
        yield response;
      }
    } on ServerException catch (e) {
      if (onTokenRefresh != null) {
        switch (_classify(response: e.parsedResponse, exception: e)) {
          case AuthFailure.refresh:
            yield* _refreshAndRetry(
              req,
              contextHeaders,
              forward,
              sentGeneration,
              originalException: e,
            );
            return;
          case AuthFailure.revoke:
            _handleRevokeToken();
            rethrow; // still surfaces the real HTTP status/response
          case AuthFailure.none:
            break;
        }
      }
      rethrow;
    }
  }

  /// The auth headers a request sent right now should carry: the stored
  /// access token run through [accessTokenHeader], first refreshing it when
  /// [isTokenExpired] says it has expired. A failed proactive refresh revokes
  /// the session and rethrows the [RevokeTokenException].
  ///
  /// Shared by [request] and by long-lived transports that authenticate once
  /// per connection rather than per request (e.g. [WebSocketLink]'s
  /// `connection_init` payload) — so they get the same expiry check and
  /// single-flight refresh as queries and mutations.
  Future<Map<String, String>?> resolveAuthHeaders() async {
    if (accessTokenHeader == null) return null;
    if (isTokenExpired != null &&
        onTokenRefresh != null &&
        await isTokenExpired!()) {
      Logger.d(
        'Access token expired before request — attempting proactive refresh.',
        tag: 'AuthLink',
      );
      try {
        return await _refreshToken();
      } on RevokeTokenException {
        _handleRevokeToken();
        rethrow; // surfaces the real refresh failure to the caller
      }
    }
    final headers = await _buildAccessHeaders();
    return headers != null && headers.isNotEmpty ? headers : null;
  }

  /// [originalResponse]/[originalException] is the unauthorized
  /// response/exception that triggered this refresh — surfaced to the
  /// caller if the refresh itself fails, instead of silently ending the
  /// stream with no error at all.
  Stream<Response> _refreshAndRetry(
    Request req,
    Map<String, String> contextHeaders,
    NextLink forward,
    int sentGeneration, {
    Response? originalResponse,
    ServerException? originalException,
  }) async* {
    Logger.w(
      'Unauthorized response received — attempting token refresh and retry.',
      tag: 'AuthLink',
    );
    try {
      // A refresh already completed after this request was sent, so its 401
      // is for the stale token — reuse that refresh's result.
      final reusable = _coordinator.generation != sentGeneration
          ? _coordinator.lastHeaders
          : null;
      final newHeaders = reusable ?? await _refreshToken();
      if (newHeaders != null && newHeaders.isNotEmpty) {
        final retryHeaders = Map<String, String>.from(contextHeaders)
          ..addAll(newHeaders);
        final retryReq = req.withContextEntry(
          HttpLinkHeaders(headers: retryHeaders),
        );
        // Generation the retry is sent under: a long-lived stream (a
        // subscription) can outlive this token too, and a later 401 on it must
        // refresh again rather than be treated as the one-shot retry's failure.
        final retryGeneration = _coordinator.generation;
        var emitted = false;
        try {
          await for (final response in forward(retryReq)) {
            emitted = true;
            yield response;
          }
        } on ServerException catch (e) {
          // Only a stream that was delivering before it was rejected is
          // refreshed again; one that fails straight away with the fresh
          // token would otherwise loop refresh -> 401 -> refresh forever.
          if (emitted &&
              _classify(response: e.parsedResponse, exception: e) ==
                  AuthFailure.refresh) {
            yield* _refreshAndRetry(
              req,
              contextHeaders,
              forward,
              retryGeneration,
              originalException: e,
            );
            return;
          }
          rethrow;
        }
      } else {
        _handleRevokeToken();
        if (originalResponse != null) {
          yield originalResponse;
        } else if (originalException != null) {
          throw originalException;
        }
      }
    } on RevokeTokenException catch (e) {
      _handleRevokeToken();
      throw e; // the refresh failure itself, more specific than the original
    }
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  /// Reads the current access token from [TokenStorage.i] and passes it to
  /// [accessTokenHeader] — only called when a token is actually stored.
  Future<Map<String, String>?> _buildAccessHeaders() async {
    final token = await TokenStorage.i.accessToken;
    if (token == null) return null;
    return accessTokenHeader!(token);
  }

  Future<Map<String, String>?> _refreshToken() {
    if (_coordinator.ongoing != null) {
      Logger.d(
        'Token refresh already in progress — joining existing request.',
        tag: 'AuthLink',
      );
      return _coordinator.ongoing!;
    }
    Logger.d('Refreshing access token…', tag: 'AuthLink');
    final completer = Completer<Map<String, String>?>();
    _coordinator.ongoing = completer.future;
    _runRefresh(completer);
    return completer.future;
  }

  Future<void> _runRefresh(Completer<Map<String, String>?> completer) async {
    try {
      // onTokenRefresh's declared return type is FutureOr, so it has no
      // .timeout of its own — Future.sync normalizes it to a real Future
      // first (also correctly capturing a synchronous throw as an async
      // error, same as the plain `await` this replaces would have).
      final refreshFuture = Future<Map<String, String>?>.sync(
        () => onTokenRefresh!(_refreshClient),
      );
      final timeout = refreshTimeout;
      final newHeaders = timeout != null
          ? await refreshFuture.timeout(timeout)
          : await refreshFuture;
      Logger.s('Access token refreshed successfully.', tag: 'AuthLink');
      if (newHeaders != null && newHeaders.isNotEmpty) {
        _coordinator.lastHeaders = newHeaders;
        _coordinator.generation++;
      }
      completer.complete(newHeaders);
    } catch (exception, stackTrace) {
      final unanswered = _asUnanswered(exception, stackTrace);
      if (unanswered != null) {
        Logger.w(
          'No answer to the token refresh — keeping the session.',
          tag: 'AuthLink',
        );
        completer.completeError(unanswered, stackTrace);
        return;
      }
      Logger.e(
        'Failed to refresh access token — revoking.',
        error: exception,
        stackTrace: stackTrace,
        tag: 'AuthLink',
      );
      completer.completeError(
        exception is RevokeTokenException
            ? exception
            : RevokeTokenException(
                message: 'Token refresh failed: $exception',
                originalException: exception,
                originalStackTrace: stackTrace,
              ),
        stackTrace,
      );
    } finally {
      _coordinator.ongoing = null;
    }
  }

  /// [error] as a [GraphQLException] if it means the refresh got no answer from
  /// the server (offline, a timeout, a captive portal, a gateway answering for
  /// a server that is down), else `null`. That says nothing about the session,
  /// so it must not revoke it. [refreshTimeout] is not one of these: running
  /// out of it revokes, as documented there. Nor is HTTP 500, which many
  /// servers answer to a refresh token they can't read.
  static GraphQLException? _asUnanswered(Object error, StackTrace stackTrace) {
    final mapped = GraphQLExceptionExtension.fromLinkException(
      error is DioException ? classifyDioException(error, stackTrace) : error,
    );
    return switch (mapped) {
      NetworkException() ||
      TimeoutException() ||
      CertificateException() ||
      AppServerException(code: 502 || 503 || 504) => mapped,
      _ => null,
    };
  }

  void _handleRevokeToken() {
    Logger.w('Token revoked — notifying listeners.', tag: 'AuthLink');
    onRevokeToken?.call();
    notifyRevokeToken();
  }

  /// Builds a normalized [UnauthorizedContext] and dispatches to the
  /// app-supplied [isUnauthorized] when provided, else falls back to
  /// [_defaultClassify].
  AuthFailure _classify({Response? response, ServerException? exception}) {
    final context = UnauthorizedContext(
      errors: response?.errors,
      statusCode: exception?.statusCode,
      response: response,
      exception: exception,
    );
    return isUnauthorized != null
        ? isUnauthorized!(context)
        : _defaultClassify(context);
  }

  /// Treats `FORBIDDEN`/HTTP 403 (a valid token lacking permission — a
  /// refresh wouldn't grant more access) as [AuthFailure.revoke], and
  /// `UNAUTHORIZED`/`UNAUTHENTICATED`/HTTP 401 (an expired/invalid token) as
  /// [AuthFailure.refresh].
  AuthFailure _defaultClassify(UnauthorizedContext context) {
    final code = context.errorCode;
    final status = context.statusCode;
    final extStatus = context.extensionsStatus;
    if (code == 'FORBIDDEN' || status == 403 || extStatus == 403) {
      return AuthFailure.revoke;
    }
    if (code == 'UNAUTHORIZED' ||
        code == 'UNAUTHENTICATED' ||
        status == 401 ||
        extStatus == 401) {
      return AuthFailure.refresh;
    }
    return AuthFailure.none;
  }

  /// Closes the [Dio] used by the internal refresh client, but only if this
  /// [AuthLink] created it itself (see [_ownedDio]) — a caller-supplied
  /// [Dio] stays theirs to close. Deliberately does NOT call
  /// `_refreshClient.dispose()`: that would also clear the *global*
  /// revoke-token listener registry (see [clearRevokeTokenListeners]), an
  /// unrelated side effect this internal helper client shouldn't trigger.
  @override
  Future<void> dispose() async {
    _ownedDio?.close();
  }
}
