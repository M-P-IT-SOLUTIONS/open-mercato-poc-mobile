import 'dart:async';

import 'package:clock/clock.dart';
import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../api/contract.dart';
import '../api/sync_api.dart';
import '../db/database.dart';
import '../model/enums.dart';
import '../outbox/outbox_store.dart';
import 'backoff.dart';
import 'entity_handler.dart';
import 'sync_state.dart';

/// UI-independent synchronization service.
///
/// One cycle = reset stale `inFlight` → PUSH (outbox, FIFO, batched) →
/// PULL (per entity type, cursor based). Cycles never run in parallel:
/// concurrent [syncNow] calls join the running cycle.
class SyncEngine {
  SyncEngine({
    required OfflineDatabase database,
    required SyncApi api,
    required List<SyncEntityHandler> handlers,
    Clock? clock,
    BackoffPolicy? backoff,
    Uuid? uuid,
    this.pushBatchSize = 50,
    this.pullPageSize = 100,
    this.maxPushRounds = 20,
    this.maxPullPages = 50,
  }) : _db = database,
       _api = api,
       _clock = clock ?? const Clock(),
       _backoff = backoff ?? BackoffPolicy(),
       _handlers = {for (final h in handlers) h.entityType: h},
       outbox = OutboxStore(database, clock: clock, uuid: uuid);

  final OfflineDatabase _db;
  final SyncApi _api;
  final Clock _clock;
  final BackoffPolicy _backoff;

  /// Handlers in registration order — pull runs in this order, so register
  /// parents (e.g. customers) before children (comments).
  final Map<String, SyncEntityHandler> _handlers;
  final OutboxStore outbox;

  final int pushBatchSize;
  final int pullPageSize;
  final int maxPushRounds;
  final int maxPullPages;

  final _states = StreamController<SyncState>.broadcast();
  SyncState _state = const SyncState();
  Future<SyncRunResult>? _current;
  int _cyclesStarted = 0;

  SyncState get state => _state;
  Stream<SyncState> get states => _states.stream;
  bool get isSyncing => _current != null;

  /// Number of cycles actually started (joins are not counted).
  int get cyclesStarted => _cyclesStarted;

  /// Runs a sync cycle, or joins the one in progress.
  ///
  /// [ignoreBackoff] — manual sync: retry operations waiting for backoff now.
  Future<SyncRunResult> syncNow({bool ignoreBackoff = false}) =>
      _current ??= _guardedRun(ignoreBackoff: ignoreBackoff);

  Future<SyncRunResult> _guardedRun({required bool ignoreBackoff}) async {
    // Yield first so `_current` is assigned before the cycle can finish.
    await Future<void>.value();
    try {
      return await _run(ignoreBackoff: ignoreBackoff);
    } finally {
      _current = null;
    }
  }

  Future<SyncRunResult> _run({required bool ignoreBackoff}) async {
    _cyclesStarted++;
    _emit(_state.copyWith(phase: SyncPhase.syncing));
    final acc = _RunAccumulator();
    SyncOutcome outcome;
    try {
      await outbox.resetInFlight();
      outcome = await _pushAll(acc, ignoreBackoff: ignoreBackoff);
      if (outcome == SyncOutcome.success) outcome = await _pullAll(acc);
    } catch (e) {
      acc.error = e.toString();
      outcome = SyncOutcome.error;
    }
    final result = acc.toResult(outcome);
    _emit(
      SyncState(
        phase: switch (outcome) {
          SyncOutcome.success => SyncPhase.idle,
          SyncOutcome.offline => SyncPhase.offline,
          SyncOutcome.authRequired => SyncPhase.authRequired,
          SyncOutcome.serverError || SyncOutcome.error => SyncPhase.error,
        },
        lastSyncedAt: outcome == SyncOutcome.success
            ? _clock.now()
            : _state.lastSyncedAt,
        lastResult: result,
        lastError: outcome == SyncOutcome.success ? null : result.errorMessage,
      ),
    );
    return result;
  }

  // ---------------------------------------------------------------- PUSH --

  Future<SyncOutcome> _pushAll(
    _RunAccumulator acc, {
    required bool ignoreBackoff,
  }) async {
    final types = {
      for (final h in _handlers.values)
        if (h.pushable) h.entityType,
    };
    final attempted = <int>{};
    for (var round = 0; round < maxPushRounds; round++) {
      final batch = (await outbox.readyBatch(
        now: _clock.now(),
        limit: pushBatchSize,
        entityTypes: types,
        ignoreBackoff: ignoreBackoff,
      )).where((op) => !attempted.contains(op.seq)).toList();
      if (batch.isEmpty) return SyncOutcome.success;
      attempted.addAll(batch.map((o) => o.seq));

      await outbox.markInFlight(batch.map((o) => o.seq));
      final PushResponse response;
      try {
        response = await _api.push([for (final op in batch) _toWire(op)]);
      } on SyncAuthException catch (e) {
        await outbox.release(
          batch.map((o) => o.seq),
          code: e.code,
          message: e.message,
        );
        acc.error = e.message;
        return SyncOutcome.authRequired;
      } on SyncBadRequestException catch (e) {
        await _db.transaction(() async {
          for (final op in batch) {
            await outbox.markFailed(
              op.seq,
              code: e.error?.code ?? e.code,
              message: e.message,
            );
            await _handler(
              op.entityType,
            ).updateMeta(op.entityId, status: EntitySyncStatus.error);
          }
        });
        acc
          ..rejected += batch.length
          ..error = e.message;
        continue;
      } on SyncApiException catch (e) {
        await _scheduleRetry(
          batch,
          code: e.code,
          message: e.message,
          minDelay: e is SyncServerException ? e.retryAfter : null,
        );
        acc
          ..retryScheduled += batch.length
          ..error = e.message;
        return e is SyncNetworkException
            ? SyncOutcome.offline
            : SyncOutcome.serverError;
      } catch (e) {
        await _scheduleRetry(batch, code: 'unexpected', message: e.toString());
        acc
          ..retryScheduled += batch.length
          ..error = e.toString();
        return SyncOutcome.error;
      }

      final byOpId = {for (final r in response.results) r.opId: r};
      for (final op in batch) {
        final result = byOpId[op.opId];
        if (result == null) {
          await _scheduleRetry(
            [op],
            code: 'missing_result',
            message: 'Server returned no result for ${op.opId}',
          );
          acc.retryScheduled++;
          continue;
        }
        switch (result.status) {
          case OperationStatus.applied:
            await _onApplied(op, result);
            acc.applied++;
            if (result.replayed) acc.replayed++;
          case OperationStatus.conflict:
            await _onConflict(op, result);
            acc.conflicts++;
          case OperationStatus.rejected:
            await _onRejected(op, result);
            acc.rejected++;
        }
      }
    }
    return SyncOutcome.success;
  }

  PushOperation _toWire(OutboxOperation op) => PushOperation(
    opId: op.opId,
    opType: op.opType,
    entityType: op.entityType,
    entityId: op.entityId,
    baseVersion: op.baseVersion,
    payload: op.payload,
    clientTimestamp: op.updatedAt,
  );

  Future<void> _scheduleRetry(
    List<OutboxOperation> ops, {
    required String code,
    String? message,
    Duration? minDelay,
  }) => _db.transaction(() async {
    for (final op in ops) {
      var delay = _backoff.delayFor(op.attempts + 1);
      if (minDelay != null && minDelay > delay) delay = minDelay;
      await outbox.scheduleRetry(
        op,
        nextAttemptAt: _clock.now().add(delay),
        code: code,
        message: message,
      );
    }
  });

  Future<void> _onApplied(OutboxOperation op, OperationResult r) =>
      _db.transaction(() async {
        final handler = _handler(op.entityType);
        await outbox.markDone(op.seq);
        if (op.opType == OpType.delete) {
          await outbox.discardUnsettled(op.entityType, op.entityId);
          await handler.removeLocal(op.entityId);
          return;
        }
        final newVersion = r.newVersion ?? r.record?.version;
        if (newVersion != null) {
          await outbox.rebase(
            op.entityType,
            op.entityId,
            afterSeq: op.seq,
            newVersion: newVersion,
          );
        }
        final remaining = await outbox.unsettledFor(op.entityType, op.entityId);
        final record = r.record;
        if (remaining.isEmpty && record != null) {
          await handler.applyRemote(record);
        } else {
          await handler.updateMeta(
            op.entityId,
            serverVersion: newVersion == null
                ? const Value.absent()
                : Value(newVersion),
            status: _statusFor(remaining),
          );
        }
      });

  Future<void> _onConflict(OutboxOperation op, OperationResult r) =>
      _db.transaction(() async {
        final handler = _handler(op.entityType);
        await outbox.markConflict(
          op.seq,
          message: r.error?.message ?? 'Version conflict',
        );
        final local = await handler.localSnapshot(op.entityId);
        final serverRecord = r.serverRecord;
        await _db
            .into(_db.syncConflicts)
            .insert(
              SyncConflictsCompanion.insert(
                opId: op.opId,
                opType: op.opType,
                entityType: op.entityType,
                entityId: op.entityId,
                localPayload: local ?? const {},
                serverRecord: Value(serverRecord?.toJson()),
                serverVersion: Value(r.serverVersion ?? serverRecord?.version),
                detectedAt: _clock.now(),
              ),
            );
        await handler.updateMeta(
          op.entityId,
          status: EntitySyncStatus.conflict,
        );
      });

  Future<void> _onRejected(OutboxOperation op, OperationResult r) =>
      _db.transaction(() async {
        await outbox.markFailed(
          op.seq,
          code: r.error?.code ?? 'rejected',
          message: r.error?.message,
        );
        await _handler(
          op.entityType,
        ).updateMeta(op.entityId, status: EntitySyncStatus.error);
      });

  EntitySyncStatus _statusFor(List<OutboxOperation> unsettled) {
    if (unsettled.isEmpty) return EntitySyncStatus.synced;
    if (unsettled.any((o) => o.status == OutboxStatus.conflict)) {
      return EntitySyncStatus.conflict;
    }
    if (unsettled.any((o) => o.status == OutboxStatus.failed)) {
      return EntitySyncStatus.error;
    }
    return EntitySyncStatus.pending;
  }

  // ---------------------------------------------------------------- PULL --

  Future<SyncOutcome> _pullAll(_RunAccumulator acc) async {
    for (final handler in _handlers.values) {
      final type = handler.entityType;
      final stored = await _cursorFor(type);
      var runCursor = stored;
      // Cursor persisted for the next cycle. It never moves past a page in
      // which an item was skipped (entity with local changes), so skipped
      // server changes are fetched again once the entity is settled.
      var safeCursor = stored;
      var blocked = false;

      for (var page = 0; page < maxPullPages; page++) {
        final PullPage result;
        try {
          result = await _api.pull(
            type,
            cursor: runCursor,
            limit: pullPageSize,
          );
        } on SyncAuthException catch (e) {
          acc.error = e.message;
          return SyncOutcome.authRequired;
        } on SyncNetworkException catch (e) {
          acc.error = e.message;
          return SyncOutcome.offline;
        } on SyncServerException catch (e) {
          acc.error = e.message;
          return SyncOutcome.serverError;
        } on SyncApiException catch (e) {
          acc.error = e.message;
          return SyncOutcome.error;
        }

        var skipped = false;
        await _db.transaction(() async {
          for (final item in result.items) {
            if (await outbox.hasUnsettled(type, item.id)) {
              skipped = true;
              acc.pullSkipped++;
              await _refreshConflictSnapshot(type, item);
              continue;
            }
            await handler.applyRemote(item);
            acc.pulled++;
          }
          if (skipped) blocked = true;
          if (!blocked) safeCursor = result.nextCursor ?? safeCursor;
          await _saveCursor(type, safeCursor);
        });
        runCursor = result.nextCursor ?? runCursor;
        if (!result.hasMore || result.items.isEmpty) break;
      }
    }
    return SyncOutcome.success;
  }

  /// Keeps the server snapshot of an open conflict up to date.
  Future<void> _refreshConflictSnapshot(String type, RemoteRecord item) =>
      (_db.update(_db.syncConflicts)..where(
            (c) =>
                c.entityType.equals(type) &
                c.entityId.equals(item.id) &
                c.resolvedAt.isNull(),
          ))
          .write(
            SyncConflictsCompanion(
              serverRecord: Value(item.toJson()),
              serverVersion: Value(item.version),
            ),
          );

  Future<String?> _cursorFor(String type) async => (await (_db.select(
    _db.syncCursors,
  )..where((c) => c.entityType.equals(type))).getSingleOrNull())?.cursor;

  Future<void> _saveCursor(String type, String? cursor) => _db
      .into(_db.syncCursors)
      .insertOnConflictUpdate(
        SyncCursorsCompanion.insert(
          entityType: type,
          cursor: Value(cursor),
          lastPullAt: Value(_clock.now()),
        ),
      );

  /// Forces a full pull of [entityType] in the next cycle.
  Future<void> resetCursor(String entityType) => (_db.delete(
    _db.syncCursors,
  )..where((c) => c.entityType.equals(entityType))).go();

  // ----------------------------------------------------------- CONFLICTS --

  Stream<List<SyncConflict>> watchOpenConflicts() =>
      (_db.select(_db.syncConflicts)
            ..where((c) => c.resolvedAt.isNull())
            ..orderBy([(c) => OrderingTerm.desc(c.detectedAt)]))
          .watch();

  Stream<SyncConflict?> watchOpenConflictFor(String entityType, String id) =>
      (_db.select(_db.syncConflicts)
            ..where(
              (c) =>
                  c.entityType.equals(entityType) &
                  c.entityId.equals(id) &
                  c.resolvedAt.isNull(),
            )
            ..orderBy([(c) => OrderingTerm.desc(c.id)])
            ..limit(1))
          .watchSingleOrNull();

  Future<SyncConflict?> openConflictFor(String entityType, String id) =>
      watchOpenConflictFor(entityType, id).first;

  /// "Keep mine": re-sends the current local state based on the server
  /// version from the conflict snapshot (a new `opId`). Later queued
  /// operations of the entity are superseded by the full local snapshot.
  Future<void> resolveKeepLocal(int conflictId) async {
    await _db.transaction(() async {
      final c = await _conflict(conflictId);
      if (c.resolvedAt != null) return;
      final handler = _handler(c.entityType);
      final ops = await outbox.unsettledFor(c.entityType, c.entityId);
      final local = await handler.localSnapshot(c.entityId);
      final serverRecord = c.serverRecord == null
          ? null
          : RemoteRecord.fromJson(c.serverRecord!);
      final serverExists = serverRecord != null && !serverRecord.isDeleted;

      if (local == null && !serverExists) {
        // Deleted on both sides — nothing left to sync.
        await outbox.discardUnsettled(c.entityType, c.entityId);
        await handler.removeLocal(c.entityId);
        await _markResolved(conflictId, ConflictResolution.keepLocal);
        return;
      }

      final OpType opType;
      final Map<String, dynamic> payload;
      if (local == null) {
        opType = OpType.delete;
        payload = const {};
      } else if (!serverExists) {
        opType = OpType.create; // recreate a record deleted on the server
        payload = local;
      } else {
        opType = OpType.update;
        payload = local;
      }

      if (ops.isEmpty) {
        await outbox.enqueue(
          opType: opType,
          entityType: c.entityType,
          entityId: c.entityId,
          payload: payload,
          baseVersion: c.serverVersion,
        );
      } else {
        await outbox.rewrite(
          ops.first.seq,
          opType: opType,
          payload: payload,
          baseVersion: c.serverVersion,
        );
        await outbox.discardSeqs(ops.skip(1).map((o) => o.seq));
      }
      await handler.updateMeta(
        c.entityId,
        serverVersion: Value(c.serverVersion),
        status: EntitySyncStatus.pending,
      );
      await _markResolved(conflictId, ConflictResolution.keepLocal);
    });
  }

  /// "Take server": drops local changes and stores the server snapshot.
  Future<void> resolveTakeServer(int conflictId) async {
    await _db.transaction(() async {
      final c = await _conflict(conflictId);
      if (c.resolvedAt != null) return;
      final handler = _handler(c.entityType);
      await outbox.discardUnsettled(c.entityType, c.entityId);
      final serverRecord = c.serverRecord == null
          ? null
          : RemoteRecord.fromJson(c.serverRecord!);
      if (serverRecord != null && !serverRecord.isDeleted) {
        await handler.applyRemote(serverRecord);
      } else {
        await handler.removeLocal(c.entityId);
      }
      await _markResolved(conflictId, ConflictResolution.takeServer);
    });
  }

  /// Manual retry of operations rejected by the server.
  Future<void> retryFailed(String entityType, String id) =>
      _db.transaction(() async {
        final count = await outbox.retryFailed(entityType, id);
        if (count > 0) {
          await _handler(
            entityType,
          ).updateMeta(id, status: EntitySyncStatus.pending);
        }
      });

  /// Abandons unsent/rejected local changes of an entity. A record created
  /// locally disappears; otherwise the next pull restores the server state.
  Future<void> discardLocalChanges(String entityType, String id) =>
      _db.transaction(() async {
        final ops = await outbox.unsettledFor(entityType, id);
        if (ops.isEmpty) return;
        if (ops.any((o) => o.status == OutboxStatus.inFlight)) {
          throw StateError('Cannot discard while the operation is in flight');
        }
        final handler = _handler(entityType);
        final createdLocally = ops.first.opType == OpType.create;
        await outbox.discardUnsettled(entityType, id);
        await (_db.update(_db.syncConflicts)..where(
              (c) =>
                  c.entityType.equals(entityType) &
                  c.entityId.equals(id) &
                  c.resolvedAt.isNull(),
            ))
            .write(
              SyncConflictsCompanion(
                resolvedAt: Value(_clock.now()),
                resolution: const Value(ConflictResolution.takeServer),
              ),
            );
        if (createdLocally) {
          await handler.removeLocal(id);
        } else {
          await handler.updateMeta(id, status: EntitySyncStatus.synced);
          await resetCursor(entityType);
        }
      });

  Future<SyncConflict> _conflict(int id) => (_db.select(
    _db.syncConflicts,
  )..where((c) => c.id.equals(id))).getSingle();

  Future<void> _markResolved(int id, ConflictResolution resolution) =>
      (_db.update(_db.syncConflicts)..where((c) => c.id.equals(id))).write(
        SyncConflictsCompanion(
          resolvedAt: Value(_clock.now()),
          resolution: Value(resolution),
        ),
      );

  // ---------------------------------------------------------------- misc --

  /// Earliest scheduled retry (for the scheduler).
  Future<DateTime?> nextRetryAt() => outbox.nextRetryAt();

  SyncEntityHandler _handler(String type) =>
      _handlers[type] ?? (throw StateError('No SyncEntityHandler for $type'));

  void _emit(SyncState state) {
    _state = state;
    if (!_states.isClosed) _states.add(state);
  }

  Future<void> dispose() => _states.close();
}

class _RunAccumulator {
  int applied = 0;
  int replayed = 0;
  int conflicts = 0;
  int rejected = 0;
  int retryScheduled = 0;
  int pulled = 0;
  int pullSkipped = 0;
  String? error;

  SyncRunResult toResult(SyncOutcome outcome) => SyncRunResult(
    outcome: outcome,
    applied: applied,
    replayed: replayed,
    conflicts: conflicts,
    rejected: rejected,
    retryScheduled: retryScheduled,
    pulled: pulled,
    pullSkipped: pullSkipped,
    errorMessage: error,
  );
}
