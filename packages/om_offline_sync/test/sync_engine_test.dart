import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:om_offline_sync/om_offline_sync.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  late TestTime time;
  late FakeOpenMercatoServer server;
  late Device device;

  setUp(() {
    time = TestTime();
    server = seededServer(time);
    device = Device(server, time);
  });

  tearDown(() => device.close());

  test('initial pull stores customers and comments as synced', () async {
    final result = await device.sync();
    expect(result.outcome, SyncOutcome.success);
    expect(await device.customers.all(), hasLength(2));
    final comment = await device.row(seededCommentId);
    expect(comment!.syncStatus, EntitySyncStatus.synced);
    expect(comment.serverVersion, '1');
    expect(device.engine.state.phase, SyncPhase.idle);
    expect(device.engine.state.lastSyncedAt, time.now);
  });

  group('retry after error', () {
    test('network error keeps data, schedules exponential backoff', () async {
      await device.sync();
      device.goOffline();
      final id = await device.comments.create(
        customerId: acmeId,
        body: 'Offline',
      );

      final r1 = await device.sync();
      expect(r1.outcome, SyncOutcome.offline);
      expect(device.engine.state.phase, SyncPhase.offline);
      var op = (await device.unsettled(id)).single;
      expect(op.status, OutboxStatus.pending);
      expect(op.attempts, 1);
      expect(op.lastErrorCode, 'network');
      expect(op.nextAttemptAt, time.now.add(const Duration(seconds: 2)));
      expect((await device.row(id))!.body, 'Offline');

      final r2 = await device.sync(); // still offline -> attempt 2, 4 s
      expect(r2.outcome, SyncOutcome.offline);
      op = (await device.unsettled(id)).single;
      expect(op.attempts, 1, reason: 'not due yet — backoff respected');

      time.advance(const Duration(seconds: 2));
      await device.sync();
      op = (await device.unsettled(id)).single;
      expect(op.attempts, 2);
      expect(op.nextAttemptAt, time.now.add(const Duration(seconds: 4)));

      device.goOnline();
      final r3 = await device.sync();
      expect(r3.applied, 0, reason: 'backoff not elapsed');
      expect(server.find(customerCommentEntityType, id), isNull);

      time.advance(const Duration(seconds: 4));
      final r4 = await device.sync();
      expect(r4.applied, 1);
      expect(await device.unsettled(id), isEmpty);
      final row = await device.row(id);
      expect(row!.syncStatus, EntitySyncStatus.synced);
      expect(row.serverVersion, '1');
      expect(
        server.find(customerCommentEntityType, id)!.fields['body'],
        'Offline',
      );
    });

    test('manual sync ignores backoff', () async {
      await device.sync();
      device.goOffline();
      final id = await device.comments.create(customerId: acmeId, body: 'x');
      await device.sync();
      device.goOnline();
      final result = await device.sync(force: true);
      expect(result.applied, 1);
      expect(server.find(customerCommentEntityType, id), isNotNull);
    });

    test(
      'server error (503) schedules retry and reports serverError',
      () async {
        await device.sync();
        await device.comments.updateBody(seededCommentId, 'x');
        device.api.mode = FakeNetworkMode.serverError;
        final result = await device.sync();
        expect(result.outcome, SyncOutcome.serverError);
        expect(result.retryScheduled, 1);
        expect(
          (await device.unsettled(seededCommentId)).single.lastErrorCode,
          'server',
        );
      },
    );

    test('401 stops the cycle without consuming attempts or data', () async {
      await device.sync();
      await device.comments.updateBody(seededCommentId, 'x');
      device.api.mode = FakeNetworkMode.unauthorized;
      final result = await device.sync();
      expect(result.outcome, SyncOutcome.authRequired);
      expect(device.engine.state.phase, SyncPhase.authRequired);
      final op = (await device.unsettled(seededCommentId)).single;
      expect(op.status, OutboxStatus.pending);
      expect(op.attempts, 0);
      expect(op.nextAttemptAt, isNull);
      expect((await device.row(seededCommentId))!.body, 'x');

      device.goOnline();
      expect((await device.sync()).applied, 1);
    });
  });

  group('validation errors', () {
    test('rejected operation is marked failed and not retried', () async {
      await device.sync();
      await device.comments.updateBody(seededCommentId, '   ');
      final r1 = await device.sync();
      expect(r1.rejected, 1);
      final op = (await device.unsettled(seededCommentId)).single;
      expect(op.status, OutboxStatus.failed);
      expect(op.lastErrorCode, 'VALIDATION_ERROR');
      expect(
        (await device.row(seededCommentId))!.syncStatus,
        EntitySyncStatus.error,
      );

      final pushesBefore = device.api.pushCalls;
      await device.sync(force: true);
      expect(
        device.api.pushCalls,
        pushesBefore,
        reason: 'failed op not resent',
      );

      // User fixes the data -> merged into the failed op and sent again.
      await device.comments.updateBody(seededCommentId, 'Poprawiona');
      expect(await device.unsettled(seededCommentId), hasLength(1));
      final r2 = await device.sync();
      expect(r2.applied, 1);
      expect(
        server.find(customerCommentEntityType, seededCommentId)!.fields['body'],
        'Poprawiona',
      );
    });

    test('discardLocalChanges restores server state', () async {
      await device.sync();
      await device.comments.updateBody(seededCommentId, '');
      await device.sync();
      await device.engine.discardLocalChanges(
        customerCommentEntityType,
        seededCommentId,
      );
      expect(await device.unsettled(seededCommentId), isEmpty);
      await device.sync();
      expect((await device.row(seededCommentId))!.body, 'Pierwszy komentarz');
    });
  });

  group('restart with unsent queue', () {
    late Directory dir;

    setUp(() => dir = Directory.systemTemp.createTempSync('om_sync_test'));
    tearDown(() => dir.delete(recursive: true));

    test('data and queue survive reopening the database', () async {
      final file = File('${dir.path}/app.sqlite');
      final first = Device(server, time, executor: NativeDatabase(file));
      await first.sync();
      first.goOffline();
      final id = await first.comments.create(
        customerId: kowalskiId,
        body: 'Nowa',
      );
      await first.comments.updateBody(seededCommentId, 'Edytowana offline');
      // Simulate the app being killed while a request was in flight.
      final ops = await first.outbox.all();
      await first.outbox.markInFlight([ops.last.seq]);
      await first.close();

      final second = Device(server, time, executor: NativeDatabase(file));
      addTearDown(second.close);
      expect((await second.row(id))!.body, 'Nowa');
      expect((await second.row(seededCommentId))!.body, 'Edytowana offline');
      final queued = await second.outbox.all();
      expect(queued.where((o) => o.status != OutboxStatus.done), hasLength(2));

      final result = await second.sync();
      expect(result.applied, 2);
      expect(
        server.find(customerCommentEntityType, id)!.fields['body'],
        'Nowa',
      );
      expect(
        server.find(customerCommentEntityType, seededCommentId)!.fields['body'],
        'Edytowana offline',
      );
    });
  });

  group('duplicate requests (idempotency)', () {
    test('lost response + retry creates exactly one record', () async {
      await device.sync();
      final id = await device.comments.create(customerId: acmeId, body: 'Raz');
      device.api.dropNextPushResponses = 1;

      final r1 = await device.sync();
      expect(r1.outcome, SyncOutcome.offline);
      expect(
        server.find(customerCommentEntityType, id),
        isNotNull,
        reason: 'server applied it, only the response was lost',
      );
      final processed = server.processedOperationCount;

      final r2 = await device.sync(force: true);
      expect(r2.applied, 1);
      expect(r2.replayed, 1);
      expect(server.processedOperationCount, processed);
      expect(server.list(customerCommentEntityType), hasLength(2));
      expect(server.find(customerCommentEntityType, id)!.version, '1');
      expect((await device.row(id))!.syncStatus, EntitySyncStatus.synced);
    });

    test('replaying the last batch verbatim returns stored results', () async {
      final db = device.db;
      final replayable = ReplayableSyncApi(device.api);
      final engine = SyncEngine(
        database: db,
        api: replayable,
        clock: time.clock,
        handlers: [CustomersHandler(db), CustomerCommentsHandler(db)],
      );
      addTearDown(engine.dispose);
      await engine.syncNow();
      await device.comments.create(customerId: acmeId, body: 'A');
      await device.comments.updateBody(seededCommentId, 'B');
      await engine.syncNow();
      final countBefore = server.list(customerCommentEntityType).length;
      final versionBefore = server
          .find(customerCommentEntityType, seededCommentId)!
          .version;

      final replay = await replayable.replayLastPush();
      expect(replay!.results, hasLength(2));
      expect(replay.results.every((r) => r.replayed), isTrue);
      expect(
        replay.results.every((r) => r.status == OperationStatus.applied),
        isTrue,
      );
      expect(server.list(customerCommentEntityType), hasLength(countBefore));
      expect(
        server.find(customerCommentEntityType, seededCommentId)!.version,
        versionBefore,
      );
    });
  });

  group('two operations on the same record', () {
    test('edit made while the first update is in flight is chained', () async {
      await device.sync();
      final gate = Completer<void>();
      final arrived = Completer<void>();
      var calls = 0;
      device.api.beforePush = (_) async {
        if (calls++ == 0) {
          arrived.complete();
          await gate.future;
        }
      };

      await device.comments.updateBody(seededCommentId, 'A');
      final running = device.sync();
      await arrived.future; // op A is in flight now
      await device.comments.updateBody(seededCommentId, 'B');
      final ops = await device.unsettled(seededCommentId);
      expect(ops, hasLength(2), reason: 'in-flight op is never coalesced');
      expect(ops.last.baseVersion, '1');

      gate.complete();
      final result = await running;
      expect(result.applied, 2);
      expect(result.conflicts, 0, reason: 'B was rebased onto version 2');
      final remote = server.find(customerCommentEntityType, seededCommentId)!;
      expect(remote.fields['body'], 'B');
      expect(remote.version, '3');
      final row = await device.row(seededCommentId);
      expect(row!.syncStatus, EntitySyncStatus.synced);
      expect(row.serverVersion, '3');
    });

    test('two offline edits are sent as one operation', () async {
      await device.sync();
      device.goOffline();
      await device.comments.updateBody(seededCommentId, 'A');
      await device.comments.updateBody(seededCommentId, 'B');
      device.goOnline();
      final result = await device.sync();
      expect(result.applied, 1);
      expect(
        server.find(customerCommentEntityType, seededCommentId)!.version,
        '2',
      );
    });

    test('create then update after a failed attempt keeps order', () async {
      await device.sync();
      device.goOffline();
      final id = await device.comments.create(customerId: acmeId, body: 'v1');
      await device.sync(); // create attempted once -> not coalescable anymore
      await device.comments.updateBody(id, 'v2');
      device.goOnline();
      final result = await device.sync(force: true);
      expect(result.applied, 2);
      expect(result.conflicts, 0);
      final remote = server.find(customerCommentEntityType, id)!;
      expect(remote.fields['body'], 'v2');
      expect(remote.version, '2');
    });
  });

  group('concurrency guard', () {
    test('parallel syncNow calls join a single cycle', () async {
      await device.sync();
      final gate = Completer<void>();
      device.api.beforePush = (_) => gate.future;
      await device.comments.updateBody(seededCommentId, 'x');

      final a = device.sync();
      final b = device.sync();
      expect(identical(a, b), isTrue);
      expect(device.engine.isSyncing, isTrue);
      gate.complete();
      await Future.wait([a, b]);
      expect(device.engine.cyclesStarted, 2); // initial + this one
      expect(device.api.pushCalls, 1);
      expect(device.engine.isSyncing, isFalse);
    });
  });

  group('pull', () {
    test('does not overwrite records with local changes', () async {
      await device.sync();
      device.goOffline();
      await device.comments.updateBody(seededCommentId, 'Lokalna');
      await device.sync(); // fails, backoff 2 s
      device.goOnline();
      server.upsertExternal(customerCommentEntityType, seededCommentId, {
        'body': 'Serwerowa',
      });

      final result = await device.sync(); // push not due, pull runs
      expect(result.pullSkipped, 1);
      expect((await device.row(seededCommentId))!.body, 'Lokalna');
    });

    test('server delete removes the local record', () async {
      await device.sync();
      server.deleteExternal(customerCommentEntityType, seededCommentId);
      await device.sync();
      expect(await device.row(seededCommentId), isNull);
    });

    test(
      'local delete is pushed and the row removed after confirmation',
      () async {
        await device.sync();
        await device.comments.delete(seededCommentId);
        final result = await device.sync();
        expect(result.applied, 1);
        expect(
          server.find(customerCommentEntityType, seededCommentId)!.deletedAt,
          isNotNull,
        );
        expect(await device.row(seededCommentId), isNull);
      },
    );

    test('incremental pull uses the cursor', () async {
      await device.sync();
      server.upsertExternal(customerCommentEntityType, 'comment-2', {
        'customerId': kowalskiId,
        'body': 'Druga',
      });
      final result = await device.sync();
      expect(result.pulled, 1, reason: 'only the changed record is pulled');
      expect((await device.row('comment-2'))!.body, 'Druga');
    });
  });

  group('author (author_user_id)', () {
    test('is assigned by the server, not sent by the client', () async {
      await device.sync();
      final id = await device.comments.create(customerId: acmeId, body: 'x');
      expect((await device.row(id))!.authorUserId, isNull);
      final op = (await device.unsettled(id)).single;
      expect(
        op.payload.containsKey(CustomerCommentFields.authorUserId),
        isFalse,
      );

      await device.sync();
      expect(
        server.find(customerCommentEntityType, id)!.fields['authorUserId'],
        FakeOpenMercatoServer.fakeMobileUserId,
      );
      expect(
        (await device.row(id))!.authorUserId,
        FakeOpenMercatoServer.fakeMobileUserId,
      );
    });

    test('client cannot overwrite the author', () async {
      await device.sync();
      final result = server.applyOperation(
        PushOperation(
          opId: 'forged',
          opType: OpType.update,
          entityType: customerCommentEntityType,
          entityId: seededCommentId,
          baseVersion: '1',
          payload: const {'body': 'y', 'authorUserId': 'someone-else'},
          clientTimestamp: time.now,
        ),
      );
      expect(result.status, OperationStatus.applied);
      expect(result.record!.fields['authorUserId'], officeUserId);
      expect(result.record!.fields['body'], 'y');
    });

    test('editing keeps the original author', () async {
      await device.sync();
      await device.comments.updateBody(seededCommentId, 'Zmiana');
      await device.sync();
      expect((await device.row(seededCommentId))!.authorUserId, officeUserId);
    });
  });
}
