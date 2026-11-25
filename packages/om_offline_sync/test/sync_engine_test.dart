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

  test('initial pull stores customers and notes as synced', () async {
    final result = await device.sync();
    expect(result.outcome, SyncOutcome.success);
    expect(await device.customers.all(), hasLength(2));
    final note = await device.row(seededNoteId);
    expect(note!.syncStatus, EntitySyncStatus.synced);
    expect(note.serverVersion, '1');
    expect(device.engine.state.phase, SyncPhase.idle);
    expect(device.engine.state.lastSyncedAt, time.now);
  });

  group('retry after error', () {
    test('network error keeps data, schedules exponential backoff', () async {
      await device.sync();
      device.goOffline();
      final id = await device.notes.create(customerId: acmeId, body: 'Offline');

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
      expect(server.find(customerNoteEntityType, id), isNull);

      time.advance(const Duration(seconds: 4));
      final r4 = await device.sync();
      expect(r4.applied, 1);
      expect(await device.unsettled(id), isEmpty);
      final row = await device.row(id);
      expect(row!.syncStatus, EntitySyncStatus.synced);
      expect(row.serverVersion, '1');
      expect(
        server.find(customerNoteEntityType, id)!.fields['body'],
        'Offline',
      );
    });

    test('manual sync ignores backoff', () async {
      await device.sync();
      device.goOffline();
      final id = await device.notes.create(customerId: acmeId, body: 'x');
      await device.sync();
      device.goOnline();
      final result = await device.sync(force: true);
      expect(result.applied, 1);
      expect(server.find(customerNoteEntityType, id), isNotNull);
    });

    test(
      'server error (503) schedules retry and reports serverError',
      () async {
        await device.sync();
        await device.notes.updateBody(seededNoteId, 'x');
        device.api.mode = FakeNetworkMode.serverError;
        final result = await device.sync();
        expect(result.outcome, SyncOutcome.serverError);
        expect(result.retryScheduled, 1);
        expect(
          (await device.unsettled(seededNoteId)).single.lastErrorCode,
          'server',
        );
      },
    );

    test('401 stops the cycle without consuming attempts or data', () async {
      await device.sync();
      await device.notes.updateBody(seededNoteId, 'x');
      device.api.mode = FakeNetworkMode.unauthorized;
      final result = await device.sync();
      expect(result.outcome, SyncOutcome.authRequired);
      expect(device.engine.state.phase, SyncPhase.authRequired);
      final op = (await device.unsettled(seededNoteId)).single;
      expect(op.status, OutboxStatus.pending);
      expect(op.attempts, 0);
      expect(op.nextAttemptAt, isNull);
      expect((await device.row(seededNoteId))!.body, 'x');

      device.goOnline();
      expect((await device.sync()).applied, 1);
    });
  });

  group('validation errors', () {
    test('rejected operation is marked failed and not retried', () async {
      await device.sync();
      await device.notes.updateBody(seededNoteId, '   ');
      final r1 = await device.sync();
      expect(r1.rejected, 1);
      final op = (await device.unsettled(seededNoteId)).single;
      expect(op.status, OutboxStatus.failed);
      expect(op.lastErrorCode, 'VALIDATION_ERROR');
      expect(
        (await device.row(seededNoteId))!.syncStatus,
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
      await device.notes.updateBody(seededNoteId, 'Poprawiona');
      expect(await device.unsettled(seededNoteId), hasLength(1));
      final r2 = await device.sync();
      expect(r2.applied, 1);
      expect(
        server.find(customerNoteEntityType, seededNoteId)!.fields['body'],
        'Poprawiona',
      );
    });

    test('discardLocalChanges restores server state', () async {
      await device.sync();
      await device.notes.updateBody(seededNoteId, '');
      await device.sync();
      await device.engine.discardLocalChanges(
        customerNoteEntityType,
        seededNoteId,
      );
      expect(await device.unsettled(seededNoteId), isEmpty);
      await device.sync();
      expect((await device.row(seededNoteId))!.body, 'Pierwsza notatka');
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
      final id = await first.notes.create(customerId: kowalskiId, body: 'Nowa');
      await first.notes.updateBody(seededNoteId, 'Edytowana offline');
      // Simulate the app being killed while a request was in flight.
      final ops = await first.outbox.all();
      await first.outbox.markInFlight([ops.last.seq]);
      await first.close();

      final second = Device(server, time, executor: NativeDatabase(file));
      addTearDown(second.close);
      expect((await second.row(id))!.body, 'Nowa');
      expect((await second.row(seededNoteId))!.body, 'Edytowana offline');
      final queued = await second.outbox.all();
      expect(queued.where((o) => o.status != OutboxStatus.done), hasLength(2));

      final result = await second.sync();
      expect(result.applied, 2);
      expect(server.find(customerNoteEntityType, id)!.fields['body'], 'Nowa');
      expect(
        server.find(customerNoteEntityType, seededNoteId)!.fields['body'],
        'Edytowana offline',
      );
    });
  });

  group('duplicate requests (idempotency)', () {
    test('lost response + retry creates exactly one record', () async {
      await device.sync();
      final id = await device.notes.create(customerId: acmeId, body: 'Raz');
      device.api.dropNextPushResponses = 1;

      final r1 = await device.sync();
      expect(r1.outcome, SyncOutcome.offline);
      expect(
        server.find(customerNoteEntityType, id),
        isNotNull,
        reason: 'server applied it, only the response was lost',
      );
      final processed = server.processedOperationCount;

      final r2 = await device.sync(force: true);
      expect(r2.applied, 1);
      expect(r2.replayed, 1);
      expect(server.processedOperationCount, processed);
      expect(server.list(customerNoteEntityType), hasLength(2));
      expect(server.find(customerNoteEntityType, id)!.version, '1');
      expect((await device.row(id))!.syncStatus, EntitySyncStatus.synced);
    });

    test('replaying the last batch verbatim returns stored results', () async {
      final db = device.db;
      final replayable = ReplayableSyncApi(device.api);
      final engine = SyncEngine(
        database: db,
        api: replayable,
        clock: time.clock,
        handlers: [CustomersHandler(db), CustomerNotesHandler(db)],
      );
      addTearDown(engine.dispose);
      await engine.syncNow();
      await device.notes.create(customerId: acmeId, body: 'A');
      await device.notes.updateBody(seededNoteId, 'B');
      await engine.syncNow();
      final countBefore = server.list(customerNoteEntityType).length;
      final versionBefore = server
          .find(customerNoteEntityType, seededNoteId)!
          .version;

      final replay = await replayable.replayLastPush();
      expect(replay!.results, hasLength(2));
      expect(replay.results.every((r) => r.replayed), isTrue);
      expect(
        replay.results.every((r) => r.status == OperationStatus.applied),
        isTrue,
      );
      expect(server.list(customerNoteEntityType), hasLength(countBefore));
      expect(
        server.find(customerNoteEntityType, seededNoteId)!.version,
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

      await device.notes.updateBody(seededNoteId, 'A');
      final running = device.sync();
      await arrived.future; // op A is in flight now
      await device.notes.updateBody(seededNoteId, 'B');
      final ops = await device.unsettled(seededNoteId);
      expect(ops, hasLength(2), reason: 'in-flight op is never coalesced');
      expect(ops.last.baseVersion, '1');

      gate.complete();
      final result = await running;
      expect(result.applied, 2);
      expect(result.conflicts, 0, reason: 'B was rebased onto version 2');
      final remote = server.find(customerNoteEntityType, seededNoteId)!;
      expect(remote.fields['body'], 'B');
      expect(remote.version, '3');
      final row = await device.row(seededNoteId);
      expect(row!.syncStatus, EntitySyncStatus.synced);
      expect(row.serverVersion, '3');
    });

    test('two offline edits are sent as one operation', () async {
      await device.sync();
      device.goOffline();
      await device.notes.updateBody(seededNoteId, 'A');
      await device.notes.updateBody(seededNoteId, 'B');
      device.goOnline();
      final result = await device.sync();
      expect(result.applied, 1);
      expect(server.find(customerNoteEntityType, seededNoteId)!.version, '2');
    });

    test('create then update after a failed attempt keeps order', () async {
      await device.sync();
      device.goOffline();
      final id = await device.notes.create(customerId: acmeId, body: 'v1');
      await device.sync(); // create attempted once -> not coalescable anymore
      await device.notes.updateBody(id, 'v2');
      device.goOnline();
      final result = await device.sync(force: true);
      expect(result.applied, 2);
      expect(result.conflicts, 0);
      final remote = server.find(customerNoteEntityType, id)!;
      expect(remote.fields['body'], 'v2');
      expect(remote.version, '2');
    });
  });

  group('concurrency guard', () {
    test('parallel syncNow calls join a single cycle', () async {
      await device.sync();
      final gate = Completer<void>();
      device.api.beforePush = (_) => gate.future;
      await device.notes.updateBody(seededNoteId, 'x');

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
      await device.notes.updateBody(seededNoteId, 'Lokalna');
      await device.sync(); // fails, backoff 2 s
      device.goOnline();
      server.upsertExternal(customerNoteEntityType, seededNoteId, {
        'body': 'Serwerowa',
      });

      final result = await device.sync(); // push not due, pull runs
      expect(result.pullSkipped, 1);
      expect((await device.row(seededNoteId))!.body, 'Lokalna');
    });

    test('server delete removes the local record', () async {
      await device.sync();
      server.deleteExternal(customerNoteEntityType, seededNoteId);
      await device.sync();
      expect(await device.row(seededNoteId), isNull);
    });

    test(
      'local delete is pushed and the row removed after confirmation',
      () async {
        await device.sync();
        await device.notes.delete(seededNoteId);
        final result = await device.sync();
        expect(result.applied, 1);
        expect(
          server.find(customerNoteEntityType, seededNoteId)!.deletedAt,
          isNotNull,
        );
        expect(await device.row(seededNoteId), isNull);
      },
    );

    test('incremental pull uses the cursor', () async {
      await device.sync();
      server.upsertExternal(customerNoteEntityType, 'note-2', {
        'customerId': kowalskiId,
        'body': 'Druga',
      });
      final result = await device.sync();
      expect(result.pulled, 1, reason: 'only the changed record is pulled');
      expect((await device.row('note-2'))!.body, 'Druga');
    });
  });
}
