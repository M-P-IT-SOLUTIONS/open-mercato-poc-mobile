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
    CustomerNotes,
    OutboxOperations,
    SyncConflicts,
    SyncCursors,
  ],
)
class OfflineDatabase extends _$OfflineDatabase {
  OfflineDatabase(super.executor);

  @override
  int get schemaVersion => 1;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) => m.createAll(),
    // Future schema changes: add `onUpgrade` steps generated with
    // `dart run drift_dev make-migrations`.
  );
}
