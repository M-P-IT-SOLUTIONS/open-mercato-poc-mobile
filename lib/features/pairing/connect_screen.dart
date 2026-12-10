import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/credentials_store.dart';
import 'pairing_client.dart';
import 'pairing_link.dart';
import 'qr_scan_screen.dart';

/// First screen when the app has no Open Mercato session: log in by scanning
/// the QR code from the backend, or by typing the 6-digit code shown under it.
class ConnectScreen extends StatefulWidget {
  const ConnectScreen({
    super.key,
    required this.credentials,
    required this.client,
    required this.onConnected,
    required this.defaultServerUrl,
    this.openScanner,
  });

  final CredentialsStore credentials;
  final PairingClient client;

  /// Called after the session was stored.
  final void Function(OmSession session) onConnected;

  /// Server for the typed code (the digits do not carry it, the QR code does).
  final String defaultServerUrl;

  /// Opens the camera and returns the scanned text (overridable in tests).
  final Future<String?> Function(BuildContext context)? openScanner;

  /// `crm.firma.pl` -> `https://crm.firma.pl`; null when it is not an address.
  static String? normalizeServerUrl(String input) {
    var text = input.trim();
    if (text.isEmpty) return null;
    if (!text.contains('://')) text = 'https://$text';
    final uri = Uri.tryParse(text);
    if (uri == null ||
        uri.host.isEmpty ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      return null;
    }
    return text.endsWith('/') ? text.substring(0, text.length - 1) : text;
  }

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  final _codeController = TextEditingController();
  late final _serverController = TextEditingController(
    text: widget.defaultServerUrl,
  );
  bool _busy = false;
  bool _editServer = false;
  String? _error;

  @override
  void dispose() {
    _codeController.dispose();
    _serverController.dispose();
    super.dispose();
  }

  Future<void> _connectWithCode() async {
    final code = _codeController.text.replaceAll(RegExp(r'\s'), '');
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      setState(() => _error = 'Wpisz 6 cyfr kodu z panelu Open Mercato.');
      return;
    }
    final server = ConnectScreen.normalizeServerUrl(_serverController.text);
    if (server == null) {
      setState(() {
        _editServer = true;
        _error = 'Podaj adres serwera, np. https://crm.firma.pl.';
      });
      return;
    }
    await _run(
      () async => widget.client.pairWithShortCode(
        server,
        code,
        deviceId: await widget.credentials.deviceId(),
      ),
    );
  }

  Future<void> _scan() async {
    final open =
        widget.openScanner ??
        (context) => Navigator.of(
          context,
        ).push<String>(MaterialPageRoute(builder: (_) => const QrScanScreen()));
    final raw = await open(context);
    if (raw != null && mounted) await _connect(raw);
  }

  Future<void> _connect(String raw) async {
    final link = PairingLink.tryParse(raw);
    if (link == null) {
      setState(() => _error = 'To nie jest kod logowania Open Mercato.');
      return;
    }
    await _run(
      () async => widget.client.pair(
        link,
        deviceId: await widget.credentials.deviceId(),
      ),
    );
  }

  Future<void> _run(Future<OmSession> Function() redeem) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final session = await redeem();
      await widget.credentials.writeSession(session);
      widget.onConnected(session);
    } on PairingException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Połącz z Open Mercato')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Icon(Icons.qr_code_2, size: 72, color: theme.colorScheme.primary),
            const SizedBox(height: 16),
            Text(
              'Zaloguj aplikację kodem QR',
              style: theme.textTheme.titleLarge,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            const Text(
              'Na komputerze otwórz w panelu Open Mercato „Aplikacja mobilna → '
              'Logowanie w aplikacji mobilnej”, kliknij „Pokaż kod QR” i zeskanuj go.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              key: const Key('scanQrButton'),
              onPressed: _busy ? null : _scan,
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('Skanuj kod QR'),
            ),
            const SizedBox(height: 32),
            Text(
              'Albo wpisz kod spod kodu QR',
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 8),
            TextField(
              key: const Key('shortCodeField'),
              controller: _codeController,
              enabled: !_busy,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(6),
              ],
              textAlign: TextAlign.center,
              style: theme.textTheme.headlineSmall?.copyWith(letterSpacing: 8),
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                hintText: '000000',
                counterText: '',
              ),
              onSubmitted: (_) => _busy ? null : _connectWithCode(),
            ),
            const SizedBox(height: 8),
            if (_editServer)
              TextField(
                key: const Key('serverUrlField'),
                controller: _serverController,
                enabled: !_busy,
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  labelText: 'Adres serwera Open Mercato',
                  hintText: 'https://crm.firma.pl',
                ),
              )
            else
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Serwer: ${_serverController.text}',
                      key: const Key('serverUrlLabel'),
                      style: theme.textTheme.bodySmall,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton(
                    key: const Key('changeServerButton'),
                    onPressed: _busy
                        ? null
                        : () => setState(() => _editServer = true),
                    child: const Text('Zmień'),
                  ),
                ],
              ),
            const SizedBox(height: 8),
            OutlinedButton(
              key: const Key('connectWithCodeButton'),
              onPressed: _busy ? null : _connectWithCode,
              child: const Text('Połącz'),
            ),
            if (_busy) ...[
              const SizedBox(height: 24),
              const Center(child: CircularProgressIndicator()),
            ],
            if (_error != null) ...[
              const SizedBox(height: 16),
              Text(
                _error!,
                key: const Key('pairingError'),
                style: TextStyle(color: theme.colorScheme.error),
                textAlign: TextAlign.center,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
