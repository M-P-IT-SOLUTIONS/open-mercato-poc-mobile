import 'package:drift/drift.dart';

import '../api/contract.dart';
import '../model/enums.dart';

/// Bridge between the generic sync engine and a concrete local table.
///
/// To support a new entity type: create a table (with `SyncMetadataColumns`
/// when pushable), implement this interface and register the handler in the
/// `SyncEngine`. Handlers are called inside engine transactions.
abstract class SyncEntityHandler {
  /// Wire name, e.g. `customers.comment`.
  String get entityType;

  /// `false` for read-only (pull-only) entities.
  bool get pushable;

  /// Stores a server record as `synced`. Deletes the local row when the
  /// record is a tombstone. Only called when the entity has no unsettled
  /// local operations.
  Future<void> applyRemote(RemoteRecord record);

  /// Updates sync metadata of a local row (no-op when the row is missing).
  Future<void> updateMeta(
    String id, {
    Value<String?> serverVersion = const Value.absent(),
    EntitySyncStatus? status,
  });

  /// Removes the local row (e.g. after a confirmed delete).
  Future<void> removeLocal(String id);

  /// Business fields of the local row in wire format, or `null` when the row
  /// does not exist or is deleted locally.
  Future<Map<String, dynamic>?> localSnapshot(String id);
}
