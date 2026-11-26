import 'dart:async';

import 'package:om_offline_sync/om_offline_sync.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  late TestTime time;
  late FakeOpenMercatoServer server;
  late Device device;
  late StreamController<bool> connectivity;
  late SyncScheduler scheduler;
  var online = true;

  setUp(() async {
    time = TestTime();
    server = seededServer(time);
    device = Device(server, time);
    device.api.isReachable = () => online;
    connectivity = StreamController<bool>.broadcast();
    scheduler = SyncScheduler(
      engine: device.engine,
      connectivity: connectivity.stream,
      debounce: const Duration(milliseconds: 10),
      periodicInterval: const Duration(hours: 1),
      clock: time.clock,
    );
    await device.sync();
  });

  tearDown(() async {
    await scheduler.dispose();
    await connectivity.close();
    await device.close();
  });

  Future<void> waitFor(bool Function() condition) async {
    for (var i = 0; i < 100 && !condition(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(condition(), isTrue);
  }

  test('reconnect sends the queue immediately, ignoring backoff', () async {
    online = false;
    scheduler.start();
    connectivity.add(false);
    await device.comments.updateBody(seededCommentId, 'Offline');
    await scheduler.syncNow(); // fails -> backoff 2 s (test clock is frozen)
    final op = (await device.unsettled(seededCommentId)).single;
    expect(op.attempts, 1);

    online = true;
    connectivity.add(true);
    await waitFor(
      () =>
          server
              .find(customerCommentEntityType, seededCommentId)!
              .fields['body'] ==
          'Offline',
    );
  });

  test('local change requests a debounced sync when online', () async {
    scheduler.start();
    final repo = CustomerCommentsRepository(
      device.db,
      clock: time.clock,
      onLocalChange: scheduler.requestSync,
    );
    await repo.updateBody(seededCommentId, 'Auto');
    await waitFor(
      () =>
          server
              .find(customerCommentEntityType, seededCommentId)!
              .fields['body'] ==
          'Auto',
    );
  });
}
