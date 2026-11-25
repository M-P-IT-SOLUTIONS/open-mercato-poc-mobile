/// Backend used by the app.
enum SyncBackend {
  /// In-process `FakeOpenMercatoServer` (persisted to a JSON file).
  fake,

  /// Real Open Mercato with the mobile integration module.
  om,
}

/// Startup configuration, set with `--dart-define`:
///
/// ```
/// flutter run --dart-define=SYNC_BACKEND=om \
///   --dart-define=OM_BASE_URL=http://10.0.2.2:3000 \
///   --dart-define=OM_API_TOKEN=...
/// ```
class AppConfig {
  const AppConfig({
    required this.backend,
    required this.omBaseUrl,
    required this.omApiToken,
    required this.pushPath,
    required this.pullPath,
  });

  factory AppConfig.fromEnvironment() => AppConfig(
    backend: const String.fromEnvironment('SYNC_BACKEND') == 'om'
        ? SyncBackend.om
        : SyncBackend.fake,
    omBaseUrl: const String.fromEnvironment(
      'OM_BASE_URL',
      defaultValue: 'http://10.0.2.2:3000',
    ),
    omApiToken: const String.fromEnvironment('OM_API_TOKEN'),
    pushPath: const String.fromEnvironment(
      'OM_PUSH_PATH',
      defaultValue: '/api/mobile_sync/push',
    ),
    pullPath: const String.fromEnvironment(
      'OM_PULL_PATH',
      defaultValue: '/api/mobile_sync/pull',
    ),
  );

  final SyncBackend backend;
  final String omBaseUrl;

  /// Initial token (used when nothing is stored in secure storage yet).
  final String omApiToken;
  final String pushPath;
  final String pullPath;

  bool get isFake => backend == SyncBackend.fake;

  String get backendLabel =>
      isFake ? 'Fake Open Mercato (w aplikacji)' : 'Open Mercato: $omBaseUrl';
}
