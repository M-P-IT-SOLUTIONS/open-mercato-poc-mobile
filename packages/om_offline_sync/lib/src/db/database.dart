import 'package:drift/drift.dart';

import '../model/enums.dart';
import 'converters.dart';
import 'tables.dart';

export 'tables.dart';

part 'database.g.dart';

/// Local database — the single source of truth for the UI.
///
/// The executor is injected: `drift_flutter` on devices,
/// `NativeDatabase.memory()` in tests.
@DriftDatabase(
  tables: [
    Customers,
    CustomerComments,
    OutboxOperations,
    SyncConflicts,
    SyncCursors,
  ],
)
class OfflineDatabase extends _$OfflineDatabase {
  OfflineDatabase(super.executor);

  /// v1: `customer_notes` (`customers.note`, `author_name`).
  /// v2: `customer_comments` (`customers.comment`, `author_user_id`) —
  ///     aligned with OM `CustomerComment`.
  @override
  int get schemaVersion => 2;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) => m.createAll(),
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        // PoC-only data from before the rename: the old entity type no longer
        // exists on the server, so it is dropped instead of being migrated.
        await m.deleteTable('customer_notes');
        await m.createTable(customerComments);
        await m.createIndex(idxCustomerCommentsCustomer);
        for (final table in ['outbox_operations', 'sync_conflicts']) {
          await customStatement('DELETE FROM $table WHERE entity_type = ?', [
            'customers.note',
          ]);
        }
        await customStatement(
          'DELETE FROM sync_cursors WHERE entity_type = ?',
          ['customers.note'],
        );
      }
    },
  );
}
