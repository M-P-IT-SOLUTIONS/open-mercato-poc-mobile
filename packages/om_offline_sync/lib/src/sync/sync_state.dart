/// High-level state of the sync engine for the UI.
enum SyncPhase { idle, syncing, offline, authRequired, error }

/// Outcome of a single sync cycle.
enum SyncOutcome { success, offline, authRequired, serverError, error }

class SyncRunResult {
  const SyncRunResult({
    required this.outcome,
    this.applied = 0,
    this.replayed = 0,
    this.conflicts = 0,
    this.rejected = 0,
    this.retryScheduled = 0,
    this.pulled = 0,
    this.pullSkipped = 0,
    this.errorMessage,
  });

  final SyncOutcome outcome;

  /// Operations confirmed by the server (including replays).
  final int applied;

  /// Of [applied]: results returned from the server idempotency store.
  final int replayed;
  final int conflicts;
  final int rejected;
  final int retryScheduled;

  /// Server records stored locally.
  final int pulled;

  /// Server records not applied because the entity had local changes.
  final int pullSkipped;
  final String? errorMessage;

  bool get isSuccess => outcome == SyncOutcome.success;

  @override
  String toString() =>
      'SyncRunResult(${outcome.name}, applied: $applied, replayed: $replayed, '
      'conflicts: $conflicts, rejected: $rejected, retry: $retryScheduled, '
      'pulled: $pulled, skipped: $pullSkipped'
      '${errorMessage == null ? '' : ', error: $errorMessage'})';
}

class SyncState {
  const SyncState({
    this.phase = SyncPhase.idle,
    this.lastSyncedAt,
    this.lastResult,
    this.lastError,
  });

  final SyncPhase phase;

  /// Last fully successful cycle (push + pull).
  final DateTime? lastSyncedAt;
  final SyncRunResult? lastResult;
  final String? lastError;

  SyncState copyWith({
    SyncPhase? phase,
    DateTime? lastSyncedAt,
    SyncRunResult? lastResult,
    String? lastError,
    bool clearError = false,
  }) => SyncState(
    phase: phase ?? this.phase,
    lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
    lastResult: lastResult ?? this.lastResult,
    lastError: clearError ? null : (lastError ?? this.lastError),
  );
}
