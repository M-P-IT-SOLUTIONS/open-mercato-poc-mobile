import 'package:drift_flutter/drift_flutter.dart';
import 'package:om_offline_sync/om_offline_sync.dart';

import 'app_config.dart';
import 'connectivity_monitor.dart';
import 'credentials_store.dart';
import 'fake_backend.dart';

/// Composition root: wires the database, API, engine and scheduler.
class AppServices {
  AppServices._({
    required this.config,
    required this.db,
    required this.api,
    required this.engine,
    required this.scheduler,
    required this.comments,
    required this.customers,
    required this.connectivity,
    required this.credentials,
    this.fakeApi,
    this.fakePersistence,
  });

  /// Production wiring (device).
  ///
  /// In OM mode the server is the one from the paired session ([baseUrl],
  /// taken from the QR code) and a `401` is retried once with a token from
  /// [refreshAccessToken].
  static Future<AppServices> create(
    AppConfig config, {
    CredentialsStore? credentialsStore,
    String? baseUrl,
    AccessTokenRefresher? refreshAccessToken,
  }) async {
    final connectivity = PlatformConnectivityMonitor();
    await connectivity.start();
    final credentials =
        credentialsStore ??
        SecureCredentialsStore(initialToken: config.omApiToken);

    FakeSyncApi? fakeApi;
    FakeBackendPersistence? persistence;
    final SyncApi baseApi;
    if (config.isFake) {
      persistence = await FakeBackendPersistence.open();
      fakeApi = FakeSyncApi(
        persistence.server,
        latency: const Duration(milliseconds: 400),
        // Airplane mode on the device also "cuts" the in-app fake server.
        isReachable: () => connectivity.isOnline,
      );
      baseApi = fakeApi;
    } else {
      baseApi = HttpSyncApi.create(
        baseUrl: baseUrl ?? config.omBaseUrl,
        tokenProvider: credentials.readToken,
        pushPath: config.pushPath,
        pullPath: config.pullPath,
        refreshAccessToken: refreshAccessToken,
      );
    }

    return build(
      config: config,
      db: OfflineDatabase(driftDatabase(name: 'om_offline_sync')),
      baseApi: baseApi,
      connectivity: connectivity,
      credentials: credentials,
      fakeApi: fakeApi,
      fakePersistence: persistence,
    );
  }

  /// Wiring with injected parts (widget tests, alternative platforms).
  static AppServices build({
    required AppConfig config,
    required OfflineDatabase db,
    required SyncApi baseApi,
    required ConnectivityMonitor connectivity,
    required CredentialsStore credentials,
    FakeSyncApi? fakeApi,
    FakeBackendPersistence? fakePersistence,
    Duration periodicSync = const Duration(seconds: 60),
  }) {
    final api = ReplayableSyncApi(baseApi);
    final engine = SyncEngine(
      database: db,
      api: api,
      handlers: [CustomersHandler(db), CustomerCommentsHandler(db)],
    );
    final scheduler = SyncScheduler(
      engine: engine,
      connectivity: connectivity.changes,
      initiallyOnline: connectivity.isOnline,
      periodicInterval: periodicSync,
    );
    final comments = CustomerCommentsRepository(
      db,
      onLocalChange: scheduler.requestSync,
    );
    return AppServices._(
      config: config,
      db: db,
      api: api,
      engine: engine,
      scheduler: scheduler,
      comments: comments,
      customers: CustomersRepository(db),
      connectivity: connectivity,
      credentials: credentials,
      fakeApi: fakeApi,
      fakePersistence: fakePersistence,
    );
  }

  final AppConfig config;
  final OfflineDatabase db;
  final ReplayableSyncApi api;
  final SyncEngine engine;
  final SyncScheduler scheduler;
  final CustomerCommentsRepository comments;
  final CustomersRepository customers;
  final ConnectivityMonitor connectivity;
  final CredentialsStore credentials;

  /// Only in fake mode.
  final FakeSyncApi? fakeApi;
  final FakeBackendPersistence? fakePersistence;

  FakeOpenMercatoServer? get fakeServer => fakeApi?.server;

  /// Set by the app root in OM mode: forgets the session and local data and
  /// returns to the "Connect" screen ("Disconnect this device").
  Future<void> Function()? disconnect;

  void start() => scheduler.start();

  /// Demo reset: clears the local database and (in fake mode) the server.
  Future<void> resetDemo() async {
    await db.transaction(() async {
      for (final table in db.allTables) {
        await db.delete(table).go();
      }
    });
    await fakePersistence?.reset();
  }

  Future<void> dispose() async {
    await scheduler.dispose();
    await engine.dispose();
    await connectivity.dispose();
    await db.close();
  }
}
