import 'package:flutter/material.dart';

import '../features/pairing/connect_screen.dart';
import '../features/pairing/pairing_client.dart';
import 'app.dart';
import 'app_config.dart';
import 'app_services.dart';
import 'credentials_store.dart';

/// Chooses what to show at start: the "Connect" screen when the app has no
/// Open Mercato session (OM mode), otherwise the app itself.
class AppRoot extends StatefulWidget {
  const AppRoot({super.key, required this.config});

  final AppConfig config;

  @override
  State<AppRoot> createState() => _AppRootState();
}

class _AppRootState extends State<AppRoot> {
  late final CredentialsStore _credentials = SecureCredentialsStore(
    initialToken: widget.config.omApiToken,
  );
  final PairingClient _pairing = PairingClient();
  AppServices? _services;
  bool _needsPairing = false;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    if (!widget.config.isFake) {
      final token = await _credentials.readToken();
      if (token == null || token.isEmpty) {
        setState(() => _needsPairing = true);
        return;
      }
    }
    await _startServices();
  }

  Future<void> _startServices() async {
    final serverUrl = await _credentials.readServerUrl();
    final services = await AppServices.create(
      widget.config,
      credentialsStore: _credentials,
      baseUrl: serverUrl,
      refreshAccessToken: () => _refresh(serverUrl ?? widget.config.omBaseUrl),
    );
    if (!widget.config.isFake) services.disconnect = _disconnect;
    if (!mounted) return;
    setState(() {
      _services = services;
      _needsPairing = false;
    });
  }

  Future<String?> _refresh(String serverUrl) async {
    final refreshToken = await _credentials.readRefreshToken();
    if (refreshToken == null) return null;
    final token = await _pairing.refresh(serverUrl, refreshToken);
    if (token != null) await _credentials.writeToken(token);
    return token;
  }

  /// Forgets the session and this user's local data, back to "Connect".
  Future<void> _disconnect() async {
    final services = _services;
    if (services == null) return;
    await services.resetDemo();
    await _credentials.clearSession();
    setState(() {
      _services = null;
      _needsPairing = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => services.dispose());
  }

  @override
  Widget build(BuildContext context) {
    final services = _services;
    if (services != null) {
      return OmMobileApp(key: ObjectKey(services), services: services);
    }
    return MaterialApp(
      title: 'Open Mercato Mobile PoC',
      debugShowCheckedModeBanner: false,
      theme: omTheme(),
      home: _needsPairing
          ? ConnectScreen(
              credentials: _credentials,
              client: _pairing,
              onConnected: (_) => _startServices(),
              defaultServerUrl: widget.config.omBaseUrl,
            )
          : const Scaffold(body: Center(child: CircularProgressIndicator())),
    );
  }
}
