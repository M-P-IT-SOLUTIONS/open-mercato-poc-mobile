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
    await device.sync(); // initial pull: comment-1 is synced with version 1
  });

  tearDown(() => device.close());

  group('local write without internet', () {
    test(
      'create stores row and outbox operation, UI sees it at once',
      () async {
        device.goOffline();
        final id = await device.comments.create(
          customerId: acmeId,
          body: 'Offline',
        );

        final visible = await device.comments.watchAll().first;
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
      final id = await device.comments.create(customerId: acmeId, body: 'v1');
      await expectLater(
        device.db.transaction(() async {
          await (device.db.update(device.db.customerComments)
                ..where((n) => n.id.equals(id)))
              .write(const CustomerCommentsCompanion(body: Value('changed')));
          // Invalid: the entity already exists -> enqueue throws.
          await device.outbox.enqueue(
            opType: OpType.create,
            entityType: customerCommentEntityType,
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
      final id = await device.comments.create(customerId: acmeId, body: 'a');
      await device.comments.updateBody(id, 'b');
      final ops = await device.unsettled(id);
      expect(ops, hasLength(1));
      expect(ops.single.opType, OpType.create);
      expect(ops.single.payload['body'], 'b');
    });

    test('create + delete -> nothing to send, row removed', () async {
      final id = await device.comments.create(customerId: acmeId, body: 'a');
      await device.comments.delete(id);
      expect(await device.unsettled(id), isEmpty);
      expect(await device.row(id), isNull);
    });

    test('update + update -> single update keeping the first base', () async {
      await device.comments.updateBody(seededCommentId, 'x');
      await device.comments.updateBody(seededCommentId, 'y');
      final ops = await device.unsettled(seededCommentId);
      expect(ops, hasLength(1));
      expect(ops.single.opType, OpType.update);
      expect(ops.single.baseVersion, '1');
      expect(ops.single.payload, {'body': 'y'});
    });

    test('update + delete -> single delete, row hidden as tombstone', () async {
      await device.comments.updateBody(seededCommentId, 'x');
      await device.comments.delete(seededCommentId);
      final ops = await device.unsettled(seededCommentId);
      expect(ops, hasLength(1));
      expect(ops.single.opType, OpType.delete);
      expect(ops.single.baseVersion, '1');
      expect((await device.row(seededCommentId))!.isDeleted, isTrue);
      final visible = await device.comments.watchAll().first;
      expect(visible.where((n) => n.id == seededCommentId), isEmpty);
    });

    test('operation that was already sent is NOT coalesced', () async {
      device.goOffline();
      await device.comments.updateBody(seededCommentId, 'x');
      await device.sync(); // attempt 1 fails -> server might have applied it
      await device.comments.updateBody(seededCommentId, 'y');
      final ops = await device.unsettled(seededCommentId);
      expect(ops, hasLength(2));
      expect(ops.first.attempts, 1);
      expect(ops.last.payload, {'body': 'y'});
    });
  });
}
