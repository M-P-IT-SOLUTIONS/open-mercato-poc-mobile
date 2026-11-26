import 'package:om_offline_sync/om_offline_sync.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

/// Scenario from the specification (§3.4):
/// 1. device A pulls a record, 2. goes offline and edits it,
/// 3. device B changes the same record on the server,
/// 4. A reconnects and pushes -> conflict, no last-write-wins.
void main() {
  late TestTime time;
  late FakeOpenMercatoServer server;
  late Device a;
  late Device b;

  setUp(() async {
    time = TestTime();
    server = seededServer(time);
    a = Device(server, time);
    b = Device(server, time);
    await a.sync();
    await b.sync();
  });

  tearDown(() async {
    await a.close();
    await b.close();
  });

  Future<SyncConflict> produceConflict() async {
    a.goOffline();
    await a.comments.updateBody(seededCommentId, 'Wersja A');
    await b.comments.updateBody(seededCommentId, 'Wersja B');
    expect((await b.sync()).applied, 1);
    a.goOnline();
    final result = await a.sync(force: true);
    expect(result.conflicts, 1);
    return (await a.engine.openConflictFor(
      customerCommentEntityType,
      seededCommentId,
    ))!;
  }

  test('conflict is detected and reported with the server version', () async {
    final conflict = await produceConflict();

    expect(conflict.opType, OpType.update);
    expect(conflict.localPayload['body'], 'Wersja A');
    expect(conflict.serverVersion, '2');
    expect(conflict.serverRecord!['body'], 'Wersja B');

    // No last-write-wins: server keeps B, A keeps its local edit.
    expect(
      server.find(customerCommentEntityType, seededCommentId)!.fields['body'],
      'Wersja B',
    );
    final row = await a.row(seededCommentId);
    expect(row!.body, 'Wersja A');
    expect(row.syncStatus, EntitySyncStatus.conflict);
    expect(
      (await a.unsettled(seededCommentId)).single.status,
      OutboxStatus.conflict,
    );
  });

  test('keep local: re-sent on top of the server version', () async {
    final conflict = await produceConflict();
    await a.engine.resolveKeepLocal(conflict.id);

    final op = (await a.unsettled(seededCommentId)).single;
    expect(op.status, OutboxStatus.pending);
    expect(op.baseVersion, '2');
    expect(op.opId, isNot(conflict.opId));

    final result = await a.sync();
    expect(result.applied, 1);
    final remote = server.find(customerCommentEntityType, seededCommentId)!;
    expect(remote.fields['body'], 'Wersja A');
    expect(remote.version, '3');
    expect((await a.row(seededCommentId))!.syncStatus, EntitySyncStatus.synced);
    expect(
      await a.engine.openConflictFor(
        customerCommentEntityType,
        seededCommentId,
      ),
      isNull,
    );
  });

  test('take server: local change dropped, server data stored', () async {
    final conflict = await produceConflict();
    await a.engine.resolveTakeServer(conflict.id);

    final row = await a.row(seededCommentId);
    expect(row!.body, 'Wersja B');
    expect(row.serverVersion, '2');
    expect(row.syncStatus, EntitySyncStatus.synced);
    expect(await a.unsettled(seededCommentId), isEmpty);
    final result = await a.sync();
    expect(result.applied, 0);
    expect(
      server.find(customerCommentEntityType, seededCommentId)!.version,
      '2',
    );
  });

  test(
    'edits made during a conflict wait and are included in keep local',
    () async {
      final conflict = await produceConflict();
      await a.comments.updateBody(seededCommentId, 'Wersja A2');
      expect(
        (await a.row(seededCommentId))!.syncStatus,
        EntitySyncStatus.conflict,
      );

      await a.sync(force: true);
      expect(
        server.find(customerCommentEntityType, seededCommentId)!.fields['body'],
        'Wersja B',
        reason: 'blocked behind the unresolved conflict',
      );

      await a.engine.resolveKeepLocal(conflict.id);
      final ops = await a.unsettled(seededCommentId);
      expect(ops, hasLength(1));
      expect(ops.single.payload['body'], 'Wersja A2');

      await a.sync();
      expect(
        server.find(customerCommentEntityType, seededCommentId)!.fields['body'],
        'Wersja A2',
      );
    },
  );

  test(
    'two concurrent updates of the same record: one wins, one conflicts',
    () async {
      await a.comments.updateBody(seededCommentId, 'A');
      await b.comments.updateBody(seededCommentId, 'B');
      final results = await Future.wait([a.sync(), b.sync()]);
      expect(results.map((r) => r.applied).reduce((x, y) => x + y), 1);
      expect(results.map((r) => r.conflicts).reduce((x, y) => x + y), 1);
      expect(
        server.find(customerCommentEntityType, seededCommentId)!.version,
        '2',
      );
    },
  );

  test('delete vs remote edit: take server restores the comment', () async {
    a.goOffline();
    await a.comments.delete(seededCommentId);
    await b.comments.updateBody(seededCommentId, 'Wersja B');
    await b.sync();
    a.goOnline();
    await a.sync(force: true);

    final conflict = (await a.engine.openConflictFor(
      customerCommentEntityType,
      seededCommentId,
    ))!;
    expect(conflict.opType, OpType.delete);
    expect(conflict.localPayload, isEmpty);
    // The local tombstone stays visible so the user can resolve it.
    final visible = await a.comments.watchAll().first;
    expect(
      visible.singleWhere((n) => n.id == seededCommentId).isDeleted,
      isTrue,
    );

    await a.engine.resolveTakeServer(conflict.id);
    final row = await a.row(seededCommentId);
    expect(row!.isDeleted, isFalse);
    expect(row.body, 'Wersja B');
  });

  test('edit vs remote delete: keep local recreates the comment', () async {
    a.goOffline();
    await a.comments.updateBody(seededCommentId, 'Wersja A');
    await b.comments.delete(seededCommentId);
    await b.sync();
    a.goOnline();
    await a.sync(force: true);

    final conflict = (await a.engine.openConflictFor(
      customerCommentEntityType,
      seededCommentId,
    ))!;
    expect(conflict.serverRecord!['deletedAt'], isNotNull);
    await a.engine.resolveKeepLocal(conflict.id);
    expect((await a.unsettled(seededCommentId)).single.opType, OpType.create);

    await a.sync();
    final remote = server.find(customerCommentEntityType, seededCommentId)!;
    expect(remote.deletedAt, isNull);
    expect(remote.fields['body'], 'Wersja A');
  });

  test('pull keeps the conflict snapshot fresh', () async {
    await produceConflict();
    await b.comments.updateBody(seededCommentId, 'Wersja B2');
    await b.sync();

    final result = await a.sync();
    expect(result.pullSkipped, 1);
    final conflict = (await a.engine.openConflictFor(
      customerCommentEntityType,
      seededCommentId,
    ))!;
    expect(conflict.serverVersion, '3');
    expect(conflict.serverRecord!['body'], 'Wersja B2');

    await a.engine.resolveKeepLocal(conflict.id);
    expect((await a.sync()).applied, 1, reason: 'no repeated conflict');
  });
}
