import 'package:clock/clock.dart';
import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../db/database.dart';
import '../model/enums.dart';

/// What [OutboxStore.enqueue] did with a new local change.
enum EnqueueOutcome {
  /// New operation appended to the queue.
  appended,

  /// Change merged into an existing, never-sent (or rejected) operation.
  coalesced,

  /// `delete` of a record whose `create` was never sent — both dropped.
  /// The caller should remove the local row entirely.
  cancelledCreate,
}

/// Aggregated outbox counters for the UI.
class OutboxStats {
  const OutboxStats({
    this.pending = 0,
    this.inFlight = 0,
    this.failed = 0,
    this.conflict = 0,
  });

  final int pending;
  final int inFlight;
  final int failed;
  final int conflict;

  /// Operations still waiting to reach the server.
  int get waiting => pending + inFlight;

  @override
  String toString() =>
      'OutboxStats(pending: $pending, inFlight: $inFlight, failed: $failed, conflict: $conflict)';
}

/// Data access + rules of the outbox queue.
///
/// Rules (see docs/plan §6):
/// * operations are sent in `seq` order (FIFO),
/// * only the oldest unsettled operation of a given entity can be sent;
///   `failed`/`conflict` block later operations of the same entity only,
/// * coalescing happens only for operations that the server has certainly
///   never applied: `pending` with `attempts == 0`, or `failed` (rejected).
class OutboxStore {
  OutboxStore(this._db, {Clock? clock, Uuid? uuid})
    : _clock = clock ?? const Clock(),
      _uuid = uuid ?? const Uuid();

  final OfflineDatabase _db;
  final Clock _clock;
  final Uuid _uuid;

  $OutboxOperationsTable get _t => _db.outboxOperations;

  String newOpId() => _uuid.v4();

  /// Queues a local change. Must be called in the same transaction as the
  /// write of the entity row (it opens a nested transaction otherwise).
  Future<EnqueueOutcome> enqueue({
    required OpType opType,
    required String entityType,
    required String entityId,
    required Map<String, dynamic> payload,
    required String? baseVersion,
  }) {
    return _db.transaction(() async {
      final now = _clock.now();
      final last = await lastUnsettled(entityType, entityId);

      if (last != null && _canCoalesce(last)) {
        if (last.opType == OpType.delete) {
          throw StateError('Entity $entityType/$entityId is already deleted');
        }
        if (opType == OpType.create) {
          throw StateError('Entity $entityType/$entityId already exists');
        }
        if (last.opType == OpType.create && opType == OpType.delete) {
          await (_db.delete(_t)..where((o) => o.seq.equals(last.seq))).go();
          return EnqueueOutcome.cancelledCreate;
        }
        final merged = opType == OpType.delete
            ? const <String, dynamic>{}
            : {...last.payload, ...payload};
        await (_db.update(_t)..where((o) => o.seq.equals(last.seq))).write(
          OutboxOperationsCompanion(
            // A fresh opId: the old one was never applied, but a rejected one
            // may have a stored result on the server.
            opId: Value(newOpId()),
            opType: Value(
              last.opType == OpType.create ? OpType.create : opType,
            ),
            payload: Value(merged),
            status: const Value(OutboxStatus.pending),
            attempts: const Value(0),
            nextAttemptAt: const Value(null),
            lastErrorCode: const Value(null),
            lastErrorMessage: const Value(null),
            updatedAt: Value(now),
          ),
        );
        return EnqueueOutcome.coalesced;
      }

      if (last != null && last.opType == OpType.delete) {
        throw StateError('Entity $entityType/$entityId is already deleted');
      }

      await _db
          .into(_t)
          .insert(
            OutboxOperationsCompanion.insert(
              opId: newOpId(),
              opType: opType,
              entityType: entityType,
              entityId: entityId,
              payload: payload,
              baseVersion: Value(baseVersion),
              status: OutboxStatus.pending,
              createdAt: now,
              updatedAt: now,
            ),
          );
      return EnqueueOutcome.appended;
    });
  }

  bool _canCoalesce(OutboxOperation op) =>
      (op.status == OutboxStatus.pending && op.attempts == 0) ||
      op.status == OutboxStatus.failed;

  Future<OutboxOperation?> lastUnsettled(String entityType, String entityId) =>
      (_db.select(_t)
            ..where(
              (o) =>
                  o.entityType.equals(entityType) &
                  o.entityId.equals(entityId) &
                  o.status.isInValues(unsettledOutboxStatuses),
            )
            ..orderBy([(o) => OrderingTerm.desc(o.seq)])
            ..limit(1))
          .getSingleOrNull();

  Future<List<OutboxOperation>> unsettledFor(
    String entityType,
    String entityId,
  ) =>
      (_db.select(_t)
            ..where(
              (o) =>
                  o.entityType.equals(entityType) &
                  o.entityId.equals(entityId) &
                  o.status.isInValues(unsettledOutboxStatuses),
            )
            ..orderBy([(o) => OrderingTerm.asc(o.seq)]))
          .get();

  Stream<List<OutboxOperation>> watchUnsettledFor(
    String entityType,
    String entityId,
  ) =>
      (_db.select(_t)
            ..where(
              (o) =>
                  o.entityType.equals(entityType) &
                  o.entityId.equals(entityId) &
                  o.status.isInValues(unsettledOutboxStatuses),
            )
            ..orderBy([(o) => OrderingTerm.asc(o.seq)]))
          .watch();

  Future<bool> hasUnsettled(String entityType, String entityId) async =>
      await lastUnsettled(entityType, entityId) != null;

  Future<bool> hasConflict(String entityType, String entityId) async {
    final row =
        await (_db.select(_t)
              ..where(
                (o) =>
                    o.entityType.equals(entityType) &
                    o.entityId.equals(entityId) &
                    o.status.equalsValue(OutboxStatus.conflict),
              )
              ..limit(1))
            .getSingleOrNull();
    return row != null;
  }

  /// Operations that can be sent now: `pending`, due (unless [ignoreBackoff]),
  /// and not blocked by an older unsettled operation of the same entity.
  Future<List<OutboxOperation>> readyBatch({
    required DateTime now,
    required int limit,
    required Set<String> entityTypes,
    bool ignoreBackoff = false,
  }) async {
    if (entityTypes.isEmpty) return const [];
    final typePlaceholders = List.filled(entityTypes.length, '?').join(', ');
    final rows = await _db
        .customSelect(
          'SELECT o.* FROM outbox_operations o '
          "WHERE o.status = 'pending' "
          'AND o.entity_type IN ($typePlaceholders) '
          'AND (? OR o.next_attempt_at IS NULL OR o.next_attempt_at <= ?) '
          'AND NOT EXISTS ('
          '  SELECT 1 FROM outbox_operations p '
          '  WHERE p.entity_type = o.entity_type AND p.entity_id = o.entity_id '
          '  AND p.seq < o.seq '
          "  AND p.status IN ('pending', 'inFlight', 'failed', 'conflict')"
          ') '
          'ORDER BY o.seq LIMIT ?',
          variables: [
            for (final type in entityTypes) Variable.withString(type),
            Variable.withBool(ignoreBackoff),
            Variable.withDateTime(now),
            Variable.withInt(limit),
          ],
          readsFrom: {_t},
        )
        .get();
    return [for (final row in rows) _t.map(row.data)];
  }

  Future<void> markInFlight(Iterable<int> seqs) =>
      (_db.update(_t)..where((o) => o.seq.isIn(seqs))).write(
        OutboxOperationsCompanion(
          status: const Value(OutboxStatus.inFlight),
          updatedAt: Value(_clock.now()),
        ),
      );

  /// Crash/kill recovery: operations left `inFlight` go back to `pending`.
  /// Safe because the server is idempotent per `opId`.
  Future<int> resetInFlight() =>
      (_db.update(
        _t,
      )..where((o) => o.status.equalsValue(OutboxStatus.inFlight))).write(
        OutboxOperationsCompanion(
          status: const Value(OutboxStatus.pending),
          updatedAt: Value(_clock.now()),
        ),
      );

  /// Back to `pending` without counting an attempt (e.g. auth error).
  Future<void> release(
    Iterable<int> seqs, {
    required String code,
    String? message,
  }) => (_db.update(_t)..where((o) => o.seq.isIn(seqs))).write(
    OutboxOperationsCompanion(
      status: const Value(OutboxStatus.pending),
      lastErrorCode: Value(code),
      lastErrorMessage: Value(message),
      updatedAt: Value(_clock.now()),
    ),
  );

  Future<void> scheduleRetry(
    OutboxOperation op, {
    required DateTime nextAttemptAt,
    required String code,
    String? message,
  }) => (_db.update(_t)..where((o) => o.seq.equals(op.seq))).write(
    OutboxOperationsCompanion(
      status: const Value(OutboxStatus.pending),
      attempts: Value(op.attempts + 1),
      nextAttemptAt: Value(nextAttemptAt),
      lastErrorCode: Value(code),
      lastErrorMessage: Value(message),
      updatedAt: Value(_clock.now()),
    ),
  );

  Future<void> markDone(int seq) =>
      (_db.update(_t)..where((o) => o.seq.equals(seq))).write(
        OutboxOperationsCompanion(
          status: const Value(OutboxStatus.done),
          attempts: const Value.absent(),
          nextAttemptAt: const Value(null),
          lastErrorCode: const Value(null),
          lastErrorMessage: const Value(null),
          updatedAt: Value(_clock.now()),
        ),
      );

  Future<void> markFailed(int seq, {required String code, String? message}) =>
      (_db.update(_t)..where((o) => o.seq.equals(seq))).write(
        OutboxOperationsCompanion(
          status: const Value(OutboxStatus.failed),
          nextAttemptAt: const Value(null),
          lastErrorCode: Value(code),
          lastErrorMessage: Value(message),
          updatedAt: Value(_clock.now()),
        ),
      );

  Future<void> markConflict(int seq, {String? message}) =>
      (_db.update(_t)..where((o) => o.seq.equals(seq))).write(
        OutboxOperationsCompanion(
          status: const Value(OutboxStatus.conflict),
          nextAttemptAt: const Value(null),
          lastErrorCode: const Value('conflict'),
          lastErrorMessage: Value(message),
          updatedAt: Value(_clock.now()),
        ),
      );

  /// Version chaining: after the server confirmed an operation, later pending
  /// operations of the same entity are based on the new version.
  Future<void> rebase(
    String entityType,
    String entityId, {
    required int afterSeq,
    required String newVersion,
  }) =>
      (_db.update(_t)..where(
            (o) =>
                o.entityType.equals(entityType) &
                o.entityId.equals(entityId) &
                o.seq.isBiggerThanValue(afterSeq) &
                o.status.isInValues(const [
                  OutboxStatus.pending,
                  OutboxStatus.failed,
                ]),
          ))
          .write(
            OutboxOperationsCompanion(
              baseVersion: Value(newVersion),
              updatedAt: Value(_clock.now()),
            ),
          );

  /// Marks all unsettled operations of an entity as `discarded`.
  Future<int> discardUnsettled(String entityType, String entityId) =>
      (_db.update(_t)..where(
            (o) =>
                o.entityType.equals(entityType) &
                o.entityId.equals(entityId) &
                o.status.isInValues(unsettledOutboxStatuses),
          ))
          .write(
            OutboxOperationsCompanion(
              status: const Value(OutboxStatus.discarded),
              nextAttemptAt: const Value(null),
              updatedAt: Value(_clock.now()),
            ),
          );

  Future<int> discardSeqs(Iterable<int> seqs) =>
      (_db.update(_t)..where((o) => o.seq.isIn(seqs))).write(
        OutboxOperationsCompanion(
          status: const Value(OutboxStatus.discarded),
          nextAttemptAt: const Value(null),
          updatedAt: Value(_clock.now()),
        ),
      );

  /// Rewrites an operation in place (keeps its position in the queue).
  Future<void> rewrite(
    int seq, {
    required OpType opType,
    required Map<String, dynamic> payload,
    required String? baseVersion,
  }) => (_db.update(_t)..where((o) => o.seq.equals(seq))).write(
    OutboxOperationsCompanion(
      opId: Value(newOpId()),
      opType: Value(opType),
      payload: Value(payload),
      baseVersion: Value(baseVersion),
      status: const Value(OutboxStatus.pending),
      attempts: const Value(0),
      nextAttemptAt: const Value(null),
      lastErrorCode: const Value(null),
      lastErrorMessage: const Value(null),
      updatedAt: Value(_clock.now()),
    ),
  );

  /// `failed` → `pending` (manual retry after the user fixed the data or the
  /// server-side cause).
  Future<int> retryFailed(String entityType, String entityId) =>
      (_db.update(_t)..where(
            (o) =>
                o.entityType.equals(entityType) &
                o.entityId.equals(entityId) &
                o.status.equalsValue(OutboxStatus.failed),
          ))
          .write(
            OutboxOperationsCompanion(
              opId: Value(newOpId()),
              status: const Value(OutboxStatus.pending),
              attempts: const Value(0),
              nextAttemptAt: const Value(null),
              updatedAt: Value(_clock.now()),
            ),
          );

  /// Earliest scheduled retry among pending operations.
  Future<DateTime?> nextRetryAt() async {
    final minExpr = _t.nextAttemptAt.min();
    final row =
        await (_db.selectOnly(_t)
              ..addColumns([minExpr])
              ..where(
                _t.status.equalsValue(OutboxStatus.pending) &
                    _t.nextAttemptAt.isNotNull(),
              ))
            .getSingle();
    return row.read(minExpr);
  }

  Future<List<OutboxOperation>> all() =>
      (_db.select(_t)..orderBy([(o) => OrderingTerm.asc(o.seq)])).get();

  Stream<List<OutboxOperation>> watchRecent({int limit = 200}) =>
      (_db.select(_t)
            ..orderBy([(o) => OrderingTerm.desc(o.seq)])
            ..limit(limit))
          .watch();

  Stream<OutboxStats> watchStats() => _db
      .customSelect(
        'SELECT status, COUNT(*) AS c FROM outbox_operations GROUP BY status',
        readsFrom: {_t},
      )
      .watch()
      .map((rows) {
        final counts = {
          for (final r in rows) r.read<String>('status'): r.read<int>('c'),
        };
        return OutboxStats(
          pending: counts[OutboxStatus.pending.name] ?? 0,
          inFlight: counts[OutboxStatus.inFlight.name] ?? 0,
          failed: counts[OutboxStatus.failed.name] ?? 0,
          conflict: counts[OutboxStatus.conflict.name] ?? 0,
        );
      });
}
