import 'package:clock/clock.dart';
import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../api/contract.dart';
import '../db/database.dart';
import '../model/enums.dart';
import '../outbox/outbox_store.dart';
import '../sync/entity_handler.dart';

/// Wire name of the demo entity — `CustomerComment` in the OM customers module.
const customerCommentEntityType = 'customers.comment';

/// Wire field names of a customer comment.
abstract final class CustomerCommentFields {
  static const customerId = 'customerId';
  static const body = 'body';

  /// OM `author_user_id`. Assigned by the server from the authenticated user;
  /// the client never sends it.
  static const authorUserId = 'authorUserId';

  /// Fields the client is allowed to write.
  static const writable = {customerId, body};
}

/// Customer comment as seen by the UI.
class CustomerComment {
  const CustomerComment({
    required this.id,
    required this.customerId,
    required this.customerName,
    required this.body,
    required this.authorUserId,
    required this.syncStatus,
    required this.serverVersion,
    required this.localUpdatedAt,
    required this.serverUpdatedAt,
    this.isDeleted = false,
  });

  factory CustomerComment.fromRows(
    CustomerCommentRow comment,
    CustomerRow? customer,
  ) => CustomerComment(
    id: comment.id,
    customerId: comment.customerId,
    customerName: customer?.displayName,
    body: comment.body,
    authorUserId: comment.authorUserId,
    syncStatus: comment.syncStatus,
    serverVersion: comment.serverVersion,
    localUpdatedAt: comment.localUpdatedAt,
    serverUpdatedAt: comment.serverUpdatedAt,
    isDeleted: comment.isDeleted,
  );

  /// Deleted locally, delete not confirmed (visible only while in conflict).
  final bool isDeleted;

  final String id;
  final String customerId;
  final String? customerName;
  final String body;
  final String? authorUserId;
  final EntitySyncStatus syncStatus;
  final String? serverVersion;
  final DateTime localUpdatedAt;
  final DateTime? serverUpdatedAt;

  bool get existsOnServer => serverVersion != null;
}

/// Sync handler for `customers.comment`.
class CustomerCommentsHandler implements SyncEntityHandler {
  CustomerCommentsHandler(this._db, {Clock? clock})
    : _clock = clock ?? const Clock();

  final OfflineDatabase _db;
  final Clock _clock;

  @override
  String get entityType => customerCommentEntityType;

  @override
  bool get pushable => true;

  @override
  Future<void> applyRemote(RemoteRecord record) async {
    if (record.isDeleted) {
      await removeLocal(record.id);
      return;
    }
    final f = record.fields;
    await _db
        .into(_db.customerComments)
        .insertOnConflictUpdate(
          CustomerCommentsCompanion.insert(
            id: record.id,
            customerId: f[CustomerCommentFields.customerId] as String,
            body: (f[CustomerCommentFields.body] as String?) ?? '',
            authorUserId: Value(
              f[CustomerCommentFields.authorUserId] as String?,
            ),
            serverVersion: Value(record.version),
            syncStatus: EntitySyncStatus.synced,
            isDeleted: const Value(false),
            serverUpdatedAt: Value(record.updatedAt),
            localUpdatedAt: record.updatedAt ?? _clock.now(),
          ),
        );
  }

  @override
  Future<void> updateMeta(
    String id, {
    Value<String?> serverVersion = const Value.absent(),
    EntitySyncStatus? status,
  }) => (_db.update(_db.customerComments)..where((n) => n.id.equals(id))).write(
    CustomerCommentsCompanion(
      serverVersion: serverVersion,
      syncStatus: status == null ? const Value.absent() : Value(status),
    ),
  );

  @override
  Future<void> removeLocal(String id) =>
      (_db.delete(_db.customerComments)..where((n) => n.id.equals(id))).go();

  @override
  Future<Map<String, dynamic>?> localSnapshot(String id) async {
    final row = await (_db.select(
      _db.customerComments,
    )..where((n) => n.id.equals(id))).getSingleOrNull();
    if (row == null || row.isDeleted) return null;
    return toFields(row);
  }

  /// Client-writable fields only (author is server-assigned).
  static Map<String, dynamic> toFields(CustomerCommentRow row) => {
    CustomerCommentFields.customerId: row.customerId,
    CustomerCommentFields.body: row.body,
  };
}

/// Local-first CRUD for customer comments. Every write stores the row and the
/// outbox operation in ONE transaction.
class CustomerCommentsRepository {
  CustomerCommentsRepository(
    this._db, {
    Clock? clock,
    Uuid? uuid,
    this.onLocalChange,
  }) : _clock = clock ?? const Clock(),
       _uuid = uuid ?? const Uuid(),
       _outbox = OutboxStore(_db, clock: clock, uuid: uuid);

  final OfflineDatabase _db;
  final Clock _clock;
  final Uuid _uuid;
  final OutboxStore _outbox;

  /// Called after every committed local change (e.g. to request a sync).
  void Function()? onLocalChange;

  $CustomerCommentsTable get _t => _db.customerComments;

  Stream<List<CustomerComment>> watchAll({String? customerId}) {
    final query =
        _db.select(_t).join([
            leftOuterJoin(
              _db.customers,
              _db.customers.id.equalsExp(_t.customerId),
            ),
          ])
          // Local tombstones stay visible while in conflict, so that the user
          // can resolve "deleted here, changed on the server".
          ..where(
            _t.isDeleted.equals(false) |
                _t.syncStatus.equalsValue(EntitySyncStatus.conflict),
          );
    if (customerId != null) query.where(_t.customerId.equals(customerId));
    query.orderBy([OrderingTerm.desc(_t.localUpdatedAt)]);
    return query.watch().map(
      (rows) => [
        for (final r in rows)
          CustomerComment.fromRows(
            r.readTable(_t),
            r.readTableOrNull(_db.customers),
          ),
      ],
    );
  }

  Stream<CustomerComment?> watchById(String id) {
    final query = _db.select(_t).join([
      leftOuterJoin(_db.customers, _db.customers.id.equalsExp(_t.customerId)),
    ])..where(_t.id.equals(id));
    return query.watchSingleOrNull().map(
      (r) => r == null
          ? null
          : CustomerComment.fromRows(
              r.readTable(_t),
              r.readTableOrNull(_db.customers),
            ),
    );
  }

  Future<CustomerCommentRow?> getRow(String id) =>
      (_db.select(_t)..where((n) => n.id.equals(id))).getSingleOrNull();

  /// Creates a comment offline-first. Returns its client-generated UUID.
  /// `authorUserId` stays `null` until the server confirms the comment.
  Future<String> create({
    required String customerId,
    required String body,
  }) async {
    final id = _uuid.v4();
    await _db.transaction(() async {
      final now = _clock.now();
      final row = CustomerCommentsCompanion.insert(
        id: id,
        customerId: customerId,
        body: body,
        syncStatus: EntitySyncStatus.pending,
        localUpdatedAt: now,
      );
      await _db.into(_t).insert(row);
      await _outbox.enqueue(
        opType: OpType.create,
        entityType: customerCommentEntityType,
        entityId: id,
        payload: {
          CustomerCommentFields.customerId: customerId,
          CustomerCommentFields.body: body,
        },
        baseVersion: null,
      );
    });
    onLocalChange?.call();
    return id;
  }

  /// Updates the comment body. Only changed fields go to the outbox (patch).
  Future<void> updateBody(String id, String body) async {
    await _db.transaction(() async {
      final row = await getRow(id);
      if (row == null || row.isDeleted) {
        throw StateError('Comment $id does not exist');
      }
      if (row.body == body) return;
      await _outbox.enqueue(
        opType: OpType.update,
        entityType: customerCommentEntityType,
        entityId: id,
        payload: {CustomerCommentFields.body: body},
        baseVersion: row.serverVersion,
      );
      await (_db.update(_t)..where((n) => n.id.equals(id))).write(
        CustomerCommentsCompanion(
          body: Value(body),
          syncStatus: Value(await _statusAfterWrite(id)),
          localUpdatedAt: Value(_clock.now()),
        ),
      );
    });
    onLocalChange?.call();
  }

  Future<void> delete(String id) async {
    await _db.transaction(() async {
      final row = await getRow(id);
      if (row == null || row.isDeleted) return;
      final outcome = await _outbox.enqueue(
        opType: OpType.delete,
        entityType: customerCommentEntityType,
        entityId: id,
        payload: const {},
        baseVersion: row.serverVersion,
      );
      if (outcome == EnqueueOutcome.cancelledCreate) {
        // Never reached the server — nothing to delete remotely.
        await (_db.delete(_t)..where((n) => n.id.equals(id))).go();
        return;
      }
      await (_db.update(_t)..where((n) => n.id.equals(id))).write(
        CustomerCommentsCompanion(
          isDeleted: const Value(true),
          syncStatus: Value(await _statusAfterWrite(id)),
          localUpdatedAt: Value(_clock.now()),
        ),
      );
    });
    onLocalChange?.call();
  }

  Future<EntitySyncStatus> _statusAfterWrite(String id) async =>
      await _outbox.hasConflict(customerCommentEntityType, id)
      ? EntitySyncStatus.conflict
      : EntitySyncStatus.pending;
}
