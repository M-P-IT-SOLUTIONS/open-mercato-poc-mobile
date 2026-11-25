import 'package:clock/clock.dart';
import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../api/contract.dart';
import '../db/database.dart';
import '../model/enums.dart';
import '../outbox/outbox_store.dart';
import '../sync/entity_handler.dart';

/// Wire name of the demo entity (to be confirmed in the contract with OM).
const customerNoteEntityType = 'customers.note';

/// Wire field names of a customer note.
abstract final class CustomerNoteFields {
  static const customerId = 'customerId';
  static const body = 'body';
  static const authorName = 'authorName';
}

/// Customer note as seen by the UI.
class CustomerNote {
  const CustomerNote({
    required this.id,
    required this.customerId,
    required this.customerName,
    required this.body,
    required this.authorName,
    required this.syncStatus,
    required this.serverVersion,
    required this.localUpdatedAt,
    required this.serverUpdatedAt,
    this.isDeleted = false,
  });

  factory CustomerNote.fromRows(CustomerNoteRow note, CustomerRow? customer) =>
      CustomerNote(
        id: note.id,
        customerId: note.customerId,
        customerName: customer?.displayName,
        body: note.body,
        authorName: note.authorName,
        syncStatus: note.syncStatus,
        serverVersion: note.serverVersion,
        localUpdatedAt: note.localUpdatedAt,
        serverUpdatedAt: note.serverUpdatedAt,
        isDeleted: note.isDeleted,
      );

  /// Deleted locally, delete not confirmed (visible only while in conflict).
  final bool isDeleted;

  final String id;
  final String customerId;
  final String? customerName;
  final String body;
  final String? authorName;
  final EntitySyncStatus syncStatus;
  final String? serverVersion;
  final DateTime localUpdatedAt;
  final DateTime? serverUpdatedAt;

  bool get existsOnServer => serverVersion != null;
}

/// Sync handler for `customers.note`.
class CustomerNotesHandler implements SyncEntityHandler {
  CustomerNotesHandler(this._db, {Clock? clock})
    : _clock = clock ?? const Clock();

  final OfflineDatabase _db;
  final Clock _clock;

  @override
  String get entityType => customerNoteEntityType;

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
        .into(_db.customerNotes)
        .insertOnConflictUpdate(
          CustomerNotesCompanion.insert(
            id: record.id,
            customerId: f[CustomerNoteFields.customerId] as String,
            body: (f[CustomerNoteFields.body] as String?) ?? '',
            authorName: Value(f[CustomerNoteFields.authorName] as String?),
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
  }) => (_db.update(_db.customerNotes)..where((n) => n.id.equals(id))).write(
    CustomerNotesCompanion(
      serverVersion: serverVersion,
      syncStatus: status == null ? const Value.absent() : Value(status),
    ),
  );

  @override
  Future<void> removeLocal(String id) =>
      (_db.delete(_db.customerNotes)..where((n) => n.id.equals(id))).go();

  @override
  Future<Map<String, dynamic>?> localSnapshot(String id) async {
    final row = await (_db.select(
      _db.customerNotes,
    )..where((n) => n.id.equals(id))).getSingleOrNull();
    if (row == null || row.isDeleted) return null;
    return toFields(row);
  }

  static Map<String, dynamic> toFields(CustomerNoteRow row) => {
    CustomerNoteFields.customerId: row.customerId,
    CustomerNoteFields.body: row.body,
    CustomerNoteFields.authorName: row.authorName,
  };
}

/// Local-first CRUD for customer notes. Every write stores the row and the
/// outbox operation in ONE transaction.
class CustomerNotesRepository {
  CustomerNotesRepository(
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

  $CustomerNotesTable get _t => _db.customerNotes;

  Stream<List<CustomerNote>> watchAll({String? customerId}) {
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
          CustomerNote.fromRows(
            r.readTable(_t),
            r.readTableOrNull(_db.customers),
          ),
      ],
    );
  }

  Stream<CustomerNote?> watchById(String id) {
    final query = _db.select(_t).join([
      leftOuterJoin(_db.customers, _db.customers.id.equalsExp(_t.customerId)),
    ])..where(_t.id.equals(id));
    return query.watchSingleOrNull().map(
      (r) => r == null
          ? null
          : CustomerNote.fromRows(
              r.readTable(_t),
              r.readTableOrNull(_db.customers),
            ),
    );
  }

  Future<CustomerNoteRow?> getRow(String id) =>
      (_db.select(_t)..where((n) => n.id.equals(id))).getSingleOrNull();

  /// Creates a note offline-first. Returns its client-generated UUID.
  Future<String> create({
    required String customerId,
    required String body,
    String? authorName,
  }) async {
    final id = _uuid.v4();
    await _db.transaction(() async {
      final now = _clock.now();
      final row = CustomerNotesCompanion.insert(
        id: id,
        customerId: customerId,
        body: body,
        authorName: Value(authorName),
        syncStatus: EntitySyncStatus.pending,
        localUpdatedAt: now,
      );
      await _db.into(_t).insert(row);
      await _outbox.enqueue(
        opType: OpType.create,
        entityType: customerNoteEntityType,
        entityId: id,
        payload: {
          CustomerNoteFields.customerId: customerId,
          CustomerNoteFields.body: body,
          CustomerNoteFields.authorName: authorName,
        },
        baseVersion: null,
      );
    });
    onLocalChange?.call();
    return id;
  }

  /// Updates the note body. Only changed fields go to the outbox (patch).
  Future<void> updateBody(String id, String body) async {
    await _db.transaction(() async {
      final row = await getRow(id);
      if (row == null || row.isDeleted) {
        throw StateError('Note $id does not exist');
      }
      if (row.body == body) return;
      await _outbox.enqueue(
        opType: OpType.update,
        entityType: customerNoteEntityType,
        entityId: id,
        payload: {CustomerNoteFields.body: body},
        baseVersion: row.serverVersion,
      );
      await (_db.update(_t)..where((n) => n.id.equals(id))).write(
        CustomerNotesCompanion(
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
        entityType: customerNoteEntityType,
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
        CustomerNotesCompanion(
          isDeleted: const Value(true),
          syncStatus: Value(await _statusAfterWrite(id)),
          localUpdatedAt: Value(_clock.now()),
        ),
      );
    });
    onLocalChange?.call();
  }

  Future<EntitySyncStatus> _statusAfterWrite(String id) async =>
      await _outbox.hasConflict(customerNoteEntityType, id)
      ? EntitySyncStatus.conflict
      : EntitySyncStatus.pending;
}
