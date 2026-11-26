import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:om_offline_sync/om_offline_sync.dart';
import 'package:open_mercato_poc_mobile/app/app.dart';
import 'package:open_mercato_poc_mobile/app/app_config.dart';
import 'package:open_mercato_poc_mobile/app/app_services.dart';
import 'package:open_mercato_poc_mobile/app/connectivity_monitor.dart';
import 'package:open_mercato_poc_mobile/app/credentials_store.dart';
import 'package:open_mercato_poc_mobile/app/fake_backend.dart';

void main() {
  // Real time and a single zone: Drift streams (started by widgets) and the
  // sync engine share one database lock, which deadlocks under FakeAsync.
  LiveTestWidgetsFlutterBinding.ensureInitialized();
  WidgetController.hitTestWarningShouldBeFatal = true;

  late AppServices services;
  late FakeSyncApi fakeApi;
  late ManualConnectivityMonitor connectivity;

  setUp(() {
    final server = FakeOpenMercatoServer();
    seedDemoData(server);
    connectivity = ManualConnectivityMonitor();
    fakeApi = FakeSyncApi(server, isReachable: () => connectivity.isOnline);
    services = AppServices.build(
      config: const AppConfig(
        backend: SyncBackend.fake,
        omBaseUrl: '',
        omApiToken: '',
        pushPath: '',
        pullPath: '',
      ),
      db: OfflineDatabase(NativeDatabase.memory()),
      baseApi: fakeApi,
      connectivity: connectivity,
      credentials: InMemoryCredentialsStore(),
      fakeApi: fakeApi,
    );
  });

  /// Pumps frames until [condition] holds (real time, max ~5 s).
  Future<void> pumpUntil(WidgetTester tester, bool Function() condition) async {
    for (var i = 0; i < 100; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (condition()) return;
    }
    fail('Condition not met in time');
  }

  testWidgets('pulls comments, edits offline and syncs back', (tester) async {
    const seededBody = 'Prosi o kontakt telefoniczny po 15:00.';
    await tester.pumpWidget(OmMobileApp(services: services));

    // Initial automatic sync (scheduler debounce) pulls the server data.
    await pumpUntil(tester, () => find.text(seededBody).evaluate().isNotEmpty);
    expect(find.text('Komentarze klientów'), findsOneWidget);

    // Offline edit through the UI.
    connectivity.online = false;
    await tester.tap(find.text(seededBody));
    await pumpUntil(tester, () => find.byType(TextField).evaluate().isNotEmpty);
    await tester.enterText(find.byType(TextField), 'Zmienione offline');
    await tester.tap(find.text('Zapisz'));
    // Back on the list (route transition finished).
    await pumpUntil(
      tester,
      () =>
          find.text('Zmienione offline').evaluate().isNotEmpty &&
          find.byType(TextField).evaluate().isEmpty,
    );
    await tester.pump(const Duration(milliseconds: 600));

    final queued = await services.engine.outbox.all();
    expect(queued.where((o) => o.status == OutboxStatus.pending), hasLength(1));
    expect(find.byIcon(Icons.cloud_upload_outlined), findsWidgets);

    // Manual sync from the app bar while still offline -> stays queued.
    await tester.tap(find.byTooltip('Synchronizuj'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      fakeApi.server
          .list(customerCommentEntityType)
          .any((r) => r.fields['body'] == 'Zmienione offline'),
      isFalse,
    );

    // Back online -> reconnect triggers the sync automatically.
    connectivity.online = true;
    bool synced() => fakeApi.server
        .list(customerCommentEntityType)
        .any((r) => r.fields['body'] == 'Zmienione offline');
    await pumpUntil(tester, synced);
    await services.engine.syncNow(); // joins/finishes the running cycle

    final row = (await services.comments.watchAll().first).firstWhere(
      (n) => n.body == 'Zmienione offline',
    );
    expect(row.syncStatus, EntitySyncStatus.synced);

    await tester.pumpWidget(const SizedBox());
    await services.dispose();
  });
}
