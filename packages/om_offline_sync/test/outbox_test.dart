import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:om_offline_sync/om_offline_sync.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  late TestTime time;
  late FakeOpenMercatoServer server;
  late Device device;

  setUp(() async {
    time = TestTime();
    server = seededServer(time);
    device = Device(server, time);
    await device.sync(); // initial pull: note-1 is synced with version 1
  });

  tearDown(() => device.close());

  group('local write without internet', () {
    test(
      'create stores row and outbox operation, UI sees it at once',
      () async {
        device.goOffline();
        final id = await device.notes.create(
          customerId: acmeId,
          body: 'Offline',
        );

        final visible = await device.notes.watchAll().first;
        expect(visible.map((n) => n.body), contains('Offline'));

        final row = await device.row(id);
        expect(row!.syncStatus, EntitySyncStatus.pending);
        expect(row.serverVersion, isNull);

        final ops = await device.unsettled(id);
        expect(ops, hasLength(1));
        expect(ops.single.opType, OpType.create);
        expect(ops.single.status, OutboxStatus.pending);
        expect(ops.single.baseVersion, isNull);
        expect(ops.single.payload, containsPair('body', 'Offline'));
        expect(ops.single.payload, containsPair('customerId', acmeId));
      },
    );

    test('row write and outbox entry are atomic (rollback together)', () async {
      final id = await device.notes.create(customerId: acmeId, body: 'v1');
      await expectLater(
        device.db.transaction(() async {
          await (device.db.update(device.db.customerNotes)
                ..where((n) => n.id.equals(id)))
              .write(const CustomerNotesCompanion(body: Value('changed')));
          // Invalid: the entity already exists -> enqueue throws.
          await device.outbox.enqueue(
            opType: OpType.create,
            entityType: customerNoteEntityType,
            entityId: id,
            payload: const {},
            baseVersion: null,
          );
        }),
        throwsStateError,
      );
      expect((await device.row(id))!.body, 'v1');
      expect(await device.unsettled(id), hasLength(1));
    });
  });

  group('coalescing of never-sent operations', () {
    test('create + update -> single create with latest data', () async {
      final id = await device.notes.create(customerId: acmeId, body: 'a');
      await device.notes.updateBody(id, 'b');
      final ops = await device.unsettled(id);
      expect(ops, hasLength(1));
      expect(ops.single.opType, OpType.create);
      expect(ops.single.payload['body'], 'b');
    });

    test('create + delete -> nothing to send, row removed', () async {
      final id = await device.notes.create(customerId: acmeId, body: 'a');
      await device.notes.delete(id);
      expect(await device.unsettled(id), isEmpty);
      expect(await device.row(id), isNull);
    });

    test('update + update -> single update keeping the first base', () async {
      await device.notes.updateBody(seededNoteId, 'x');
      await device.notes.updateBody(seededNoteId, 'y');
      final ops = await device.unsettled(seededNoteId);
      expect(ops, hasLength(1));
      expect(ops.single.opType, OpType.update);
      expect(ops.single.baseVersion, '1');
      expect(ops.single.payload, {'body': 'y'});
    });

    test('update + delete -> single delete, row hidden as tombstone', () async {
      await device.notes.updateBody(seededNoteId, 'x');
      await device.notes.delete(seededNoteId);
      final ops = await device.unsettled(seededNoteId);
      expect(ops, hasLength(1));
      expect(ops.single.opType, OpType.delete);
      expect(ops.single.baseVersion, '1');
      expect((await device.row(seededNoteId))!.isDeleted, isTrue);
      final visible = await device.notes.watchAll().first;
      expect(visible.where((n) => n.id == seededNoteId), isEmpty);
    });

    test('operation that was already sent is NOT coalesced', () async {
      device.goOffline();
      await device.notes.updateBody(seededNoteId, 'x');
      await device.sync(); // attempt 1 fails -> server might have applied it
      await device.notes.updateBody(seededNoteId, 'y');
      final ops = await device.unsettled(seededNoteId);
      expect(ops, hasLength(2));
      expect(ops.first.attempts, 1);
      expect(ops.last.payload, {'body': 'y'});
    });
  });
}
