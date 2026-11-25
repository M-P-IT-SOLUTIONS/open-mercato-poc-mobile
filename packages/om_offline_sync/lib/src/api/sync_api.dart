import 'contract.dart';

/// Transport used by the sync engine. Implementations: [HttpSyncApi] (real
/// Open Mercato), `FakeSyncApi` (tests and offline demo).
abstract interface class SyncApi {
  /// Sends a batch of operations. Results are matched by `opId`.
  Future<PushResponse> push(List<PushOperation> operations);

  /// Returns records of [entityType] changed after [cursor].
  Future<PullPage> pull(String entityType, {String? cursor, int limit = 100});
}

/// Request-level failure (as opposed to per-operation results).
sealed class SyncApiException implements Exception {
  const SyncApiException(this.message);

  final String message;

  /// Short machine-readable code stored in the outbox.
  String get code;

  @override
  String toString() => '$runtimeType($code): $message';
}

/// No connectivity, DNS failure, timeout. Retried with backoff.
class SyncNetworkException extends SyncApiException {
  const SyncNetworkException(super.message);

  @override
  String get code => 'network';
}

/// 401/403 — user must authenticate again. Operations are kept untouched.
class SyncAuthException extends SyncApiException {
  const SyncAuthException(super.message, {this.statusCode});

  final int? statusCode;

  @override
  String get code => 'auth';
}

/// 5xx / 429. Retried with backoff (respecting `Retry-After`).
class SyncServerException extends SyncApiException {
  const SyncServerException(super.message, {this.statusCode, this.retryAfter});

  final int? statusCode;
  final Duration? retryAfter;

  @override
  String get code => 'server';
}

/// 400/422 for the whole request (contract violation). Not retried.
class SyncBadRequestException extends SyncApiException {
  const SyncBadRequestException(super.message, {this.statusCode, this.error});

  final int? statusCode;
  final OperationError? error;

  @override
  String get code => 'validation';
}
