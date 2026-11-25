import 'package:clock/clock.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:om_offline_sync/om_offline_sync.dart';

/// Controllable time shared by the server and devices.
class TestTime {
  DateTime now = DateTime(2026, 11, 25, 10);

  Clock get clock => Clock(() => now);

  void advance(Duration d) => now = now.add(d);
}

const acmeId = 'cust-acme';
const kowalskiId = 'cust-kowalski';
const seededNoteId = 'note-1';

FakeOpenMercatoServer seededServer(TestTime time) {
  final server = FakeOpenMercatoServer(clock: time.clock);
  server.upsertExternal(customerEntityType, acmeId, {
    'displayName': 'ACME Sp. z o.o.',
    'kind': 'company',
  });
  server.upsertExternal(customerEntityType, kowalskiId, {
    'displayName': 'Jan Kowalski',
    'kind': 'person',
  });
  server.upsertExternal(customerNoteEntityType, seededNoteId, {
    'customerId': acmeId,
    'body': 'Pierwsza notatka',
    'authorName': 'Biuro',
  });
  return server;
}

/// One mobile device: its own local database + engine, shared fake server.
class Device {
  Device._(this.db, this.api, this.engine, this.notes, this.customers);

  factory Device(
    FakeOpenMercatoServer server,
    TestTime time, {
    QueryExecutor? executor,
  }) {
    // Several devices (databases) in one test are intentional.
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    final db = OfflineDatabase(executor ?? NativeDatabase.memory());
    final api = FakeSyncApi(server);
    final engine = SyncEngine(
      database: db,
      api: api,
      clock: time.clock,
      backoff: BackoffPolicy(jitter: 0),
      handlers: [
        CustomersHandler(db),
        CustomerNotesHandler(db, clock: time.clock),
      ],
    );
    return Device._(
      db,
      api,
      engine,
      CustomerNotesRepository(db, clock: time.clock),
      CustomersRepository(db),
    );
  }

  final OfflineDatabase db;
  final FakeSyncApi api;
  final SyncEngine engine;
  final CustomerNotesRepository notes;
  final CustomersRepository customers;

  OutboxStore get outbox => engine.outbox;

  Future<SyncRunResult> sync({bool force = false}) =>
      engine.syncNow(ignoreBackoff: force);

  Future<CustomerNoteRow?> row(String id) => notes.getRow(id);

  Future<List<OutboxOperation>> unsettled(String id) =>
      outbox.unsettledFor(customerNoteEntityType, id);

  void goOffline() => api.mode = FakeNetworkMode.offline;
  void goOnline() => api.mode = FakeNetworkMode.online;

  Future<void> close() async {
    await engine.dispose();
    await db.close();
  }
}
