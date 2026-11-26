import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:om_offline_sync/om_offline_sync.dart';
import 'package:test/test.dart';

void main() {
  test('v1 (customer_notes) -> v2 (customer_comments)', () async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

    // DDL of the tables that did not change between v1 and v2.
    final reference = OfflineDatabase(NativeDatabase.memory());
    final unchanged = await reference
        .customSelect(
          "SELECT sql FROM sqlite_master WHERE type = 'table' "
          "AND name NOT IN ('customer_comments') AND name NOT LIKE 'sqlite_%'",
        )
        .map((r) => r.read<String>('sql'))
        .get();
    await reference.close();

    final db = OfflineDatabase(
      NativeDatabase.memory(
        setup: (raw) {
          for (final ddl in unchanged) {
            raw.execute(ddl);
          }
          raw.execute(
            'CREATE TABLE customer_notes (id TEXT NOT NULL PRIMARY KEY, '
            'customer_id TEXT NOT NULL, body TEXT NOT NULL, author_name TEXT, '
            'server_version TEXT, sync_status TEXT NOT NULL, '
            'is_deleted INTEGER NOT NULL DEFAULT 0, server_updated_at INTEGER, '
            'local_updated_at INTEGER NOT NULL)',
          );
          raw.execute(
            "INSERT INTO customers (id, display_name, kind) "
            "VALUES ('c1', 'ACME', 'company')",
          );
          raw.execute(
            "INSERT INTO customer_notes (id, customer_id, body, sync_status, "
            "local_updated_at) VALUES ('n1', 'c1', 'old', 'pending', 0)",
          );
          raw.execute(
            "INSERT INTO outbox_operations (op_id, op_type, entity_type, "
            "entity_id, payload, status, attempts, created_at, updated_at) "
            "VALUES ('op1', 'create', 'customers.note', 'n1', '{}', "
            "'pending', 0, 0, 0)",
          );
          raw.execute('PRAGMA user_version = 1');
        },
      ),
    );
    addTearDown(db.close);

    final tables = await db
        .customSelect("SELECT name FROM sqlite_master WHERE type = 'table'")
        .map((r) => r.read<String>('name'))
        .get();
    expect(tables, contains('customer_comments'));
    expect(tables, isNot(contains('customer_notes')));

    // Customers survive, stale outbox entries of the old type are dropped.
    expect(await db.select(db.customers).get(), hasLength(1));
    expect(await db.select(db.outboxOperations).get(), isEmpty);

    // New table is usable, including author_user_id.
    final repo = CustomerCommentsRepository(db);
    final id = await repo.create(customerId: 'c1', body: 'new');
    expect((await repo.getRow(id))!.authorUserId, isNull);
  });
}
