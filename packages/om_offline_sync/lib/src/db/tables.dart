import 'package:drift/drift.dart';

import '../model/enums.dart';
import 'converters.dart';

/// Columns shared by every synchronized (pushable) entity table.
///
/// Adding a new entity type = new table using this mixin + a
/// `SyncEntityHandler` implementation.
mixin SyncMetadataColumns on Table {
  /// Client-generated UUID, identical to the id in Open Mercato.
  TextColumn get id => text()();

  /// Opaque version token last confirmed by the server (`null` = never synced).
  TextColumn get serverVersion => text().nullable()();

  TextColumn get syncStatus => textEnum<EntitySyncStatus>()();

  /// Local tombstone: deleted locally, delete not yet confirmed by the server.
  BoolColumn get isDeleted => boolean().withDefault(const Constant(false))();

  DateTimeColumn get serverUpdatedAt => dateTime().nullable()();
  DateTimeColumn get localUpdatedAt => dateTime()();
}

/// Read-only cache of CRM customers (pulled, never pushed).
@DataClassName('CustomerRow')
class Customers extends Table {
  TextColumn get id => text()();
  TextColumn get displayName => text()();
  TextColumn get kind => text().withDefault(const Constant('person'))();
  TextColumn get serverVersion => text().nullable()();
  DateTimeColumn get serverUpdatedAt => dateTime().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Demo entity: a CRM comment attached to a customer.
@DataClassName('CustomerCommentRow')
@TableIndex(name: 'idx_customer_comments_customer', columns: {#customerId})
class CustomerComments extends Table with SyncMetadataColumns {
  TextColumn get customerId => text()();
  TextColumn get body => text()();
  TextColumn get authorUserId => text().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Outbox: local operations waiting for synchronization.
@DataClassName('OutboxOperation')
@TableIndex(name: 'idx_outbox_entity', columns: {#entityType, #entityId})
@TableIndex(name: 'idx_outbox_status', columns: {#status})
class OutboxOperations extends Table {
  /// Global send order (FIFO).
  IntColumn get seq => integer().autoIncrement()();

  /// Idempotency key sent to the server.
  TextColumn get opId => text().unique()();

  TextColumn get opType => textEnum<OpType>()();
  TextColumn get entityType => text()();
  TextColumn get entityId => text()();

  /// Full record for `create`, changed fields for `update`, empty for `delete`.
  TextColumn get payload => text().map(const JsonMapConverter())();

  /// Version the change was based on.
  TextColumn get baseVersion => text().nullable()();

  TextColumn get status => textEnum<OutboxStatus>()();
  IntColumn get attempts => integer().withDefault(const Constant(0))();
  DateTimeColumn get nextAttemptAt => dateTime().nullable()();
  TextColumn get lastErrorCode => text().nullable()();
  TextColumn get lastErrorMessage => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
}

/// Detected conflicts together with a snapshot of the server version.
@DataClassName('SyncConflict')
@TableIndex(name: 'idx_conflicts_entity', columns: {#entityType, #entityId})
class SyncConflicts extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get opId => text()();
  TextColumn get opType => textEnum<OpType>()();
  TextColumn get entityType => text()();
  TextColumn get entityId => text()();

  /// Local business fields at detection time (`{}` when deleted locally).
  TextColumn get localPayload => text().map(const JsonMapConverter())();

  /// Server record (wire format) or `null` when it does not exist on server.
  TextColumn get serverRecord =>
      text().map(const JsonMapConverter()).nullable()();
  TextColumn get serverVersion => text().nullable()();
  DateTimeColumn get detectedAt => dateTime()();
  DateTimeColumn get resolvedAt => dateTime().nullable()();
  TextColumn get resolution => textEnum<ConflictResolution>().nullable()();
}

/// Pull cursors per entity type (values are opaque, issued by the server).
@DataClassName('SyncCursor')
class SyncCursors extends Table {
  TextColumn get entityType => text()();
  TextColumn get cursor => text().nullable()();
  DateTimeColumn get lastPullAt => dateTime().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {entityType};
}
