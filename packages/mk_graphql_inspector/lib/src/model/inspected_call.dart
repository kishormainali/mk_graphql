import 'package:gql/ast.dart' show OperationType;

/// Lifecycle state of an [InspectedCall].
enum InspectedStatus {
  /// The request is in flight.
  pending,

  /// The request completed with data and no GraphQL errors.
  ok,

  /// The server responded but reported GraphQL errors.
  graphqlError,

  /// The request failed before a GraphQL response was received.
  transportError,

  /// The consumer cancelled the stream (or it ended) before any response
  /// was recorded.
  cancelled,
}

/// One payload received on a subscription stream.
class InspectedEvent {
  /// Creates an event received at [at].
  InspectedEvent({
    required this.at,
    this.data,
    this.errors = const <Map<String, dynamic>>[],
  });

  /// When the event was received.
  final DateTime at;

  /// The event's `data` payload, if any.
  final Object? data;

  /// GraphQL errors carried by the event.
  final List<Map<String, dynamic>> errors;
}

/// A recorded GraphQL operation and its outcome.
///
/// Fields hold exactly what they are given, by reference: redaction and deep
/// copying are the caller's responsibility before `begin`/`update`, and
/// [document] is stored raw.
///
/// Request fields are immutable; response fields are filled in by the link as
/// the call progresses. Mutations should go through `InspectorStore` so that
/// listeners are notified.
class InspectedCall {
  /// Creates a call. Normally built inside `InspectorStore.begin`.
  InspectedCall({
    required this.id,
    required this.operationName,
    required this.operationType,
    required this.document,
    required this.variables,
    required this.requestHeaders,
    required this.startedAt,
    this.duration,
    this.status = InspectedStatus.pending,
    this.httpStatus,
    this.responseData,
    List<Map<String, dynamic>>? errors,
    this.transportError,
    List<InspectedEvent>? events,
    this.screen,
    this.visitId,
  }) : errors = errors ?? <Map<String, dynamic>>[],
       events = events ?? <InspectedEvent>[];

  /// Store-assigned, monotonically increasing identifier.
  final int id;

  /// The operation name, or a placeholder when anonymous.
  final String operationName;

  /// Query, mutation or subscription.
  final OperationType operationType;

  /// The printed GraphQL document.
  final String document;

  /// Variables sent with the request.
  final Map<String, Object?> variables;

  /// Request headers, exactly as supplied.
  final Map<String, String> requestHeaders;

  /// When the request started.
  final DateTime startedAt;

  /// Total time until the response (or failure); null while pending.
  Duration? duration;

  /// Current lifecycle state.
  InspectedStatus status;

  /// HTTP status code of the response, if known.
  int? httpStatus;

  /// Response `data`, if any.
  Object? responseData;

  /// GraphQL errors from the response.
  List<Map<String, dynamic>> errors;

  /// Transport-level failure description, if the call failed.
  String? transportError;

  /// Subscription events, capped by the store's `maxEventsPerCall`.
  final List<InspectedEvent> events;

  /// Name of the screen (usually the route name) that was showing when the
  /// call started, or `null` when no screen was tracked.
  ///
  /// Set from [MkGraphQLInspector.navigatorObserver] or
  /// [MkGraphQLInspector.setScreen].
  final String? screen;

  /// Identifies the visit of [screen] the call belongs to: opening the same
  /// screen twice gives two visits. `null` when no screen was tracked.
  final int? visitId;
}
