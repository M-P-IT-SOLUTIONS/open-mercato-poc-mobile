import 'package:drift/drift.dart';

import '../api/contract.dart';
import '../db/database.dart';
import '../model/enums.dart';
import '../sync/entity_handler.dart';

/// Wire name of CRM customers (read-only on mobile in the PoC).
const customerEntityType = 'customers.customer';

/// Pull-only handler for the customer cache.
class CustomersHandler implements SyncEntityHandler {
  CustomersHandler(this._db);

  final OfflineDatabase _db;

  @override
  String get entityType => customerEntityType;

  @override
  bool get pushable => false;

  @override
  Future<void> applyRemote(RemoteRecord record) async {
    if (record.isDeleted) {
      await removeLocal(record.id);
      return;
    }
    final f = record.fields;
    await _db
        .into(_db.customers)
        .insertOnConflictUpdate(
          CustomersCompanion.insert(
            id: record.id,
            displayName:
                (f['displayName'] ?? f['name'] ?? f['display_name'] ?? '?')
                    as String,
            kind: Value((f['kind'] as String?) ?? 'person'),
            serverVersion: Value(record.version),
            serverUpdatedAt: Value(record.updatedAt),
          ),
        );
  }

  @override
  Future<void> updateMeta(
    String id, {
    Value<String?> serverVersion = const Value.absent(),
    EntitySyncStatus? status,
  }) async {}

  @override
  Future<void> removeLocal(String id) =>
      (_db.delete(_db.customers)..where((c) => c.id.equals(id))).go();

  @override
  Future<Map<String, dynamic>?> localSnapshot(String id) async {
    final row = await (_db.select(
      _db.customers,
    )..where((c) => c.id.equals(id))).getSingleOrNull();
    return row == null
        ? null
        : {'displayName': row.displayName, 'kind': row.kind};
  }
}

/// Read access to cached customers.
class CustomersRepository {
  CustomersRepository(this._db);

  final OfflineDatabase _db;

  Stream<List<CustomerRow>> watchAll() => (_db.select(
    _db.customers,
  )..orderBy([(c) => OrderingTerm.asc(c.displayName)])).watch();

  Future<List<CustomerRow>> all() => (_db.select(
    _db.customers,
  )..orderBy([(c) => OrderingTerm.asc(c.displayName)])).get();
}
