/// Type of a local operation queued in the outbox.
///
/// Enum names are part of the wire contract (`opType`).
enum OpType { create, update, delete }

/// Lifecycle of an outbox operation.
enum OutboxStatus {
  /// Waiting to be sent (possibly after a backoff delay).
  pending,

  /// Sent in the current sync cycle, response not processed yet.
  inFlight,

  /// Confirmed by the server.
  done,

  /// Rejected by the server (e.g. validation). Never retried automatically.
  failed,

  /// Server reported a version conflict. Waits for a user/app decision.
  conflict,

  /// Superseded or abandoned locally (e.g. conflict resolved with server data).
  discarded,
}

/// Synchronization status of a local entity row, shown in the UI.
enum EntitySyncStatus { synced, pending, conflict, error }

/// How a conflict was resolved.
enum ConflictResolution { keepLocal, takeServer }

/// Outbox statuses that still need attention (block later ops on the entity).
const unsettledOutboxStatuses = <OutboxStatus>[
  OutboxStatus.pending,
  OutboxStatus.inFlight,
  OutboxStatus.failed,
  OutboxStatus.conflict,
];
