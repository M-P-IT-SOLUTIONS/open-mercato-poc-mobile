import 'package:flutter/material.dart';

import '../../app/credentials_store.dart';
import 'pairing_client.dart';
import 'pairing_link.dart';
import 'qr_scan_screen.dart';

/// First screen when the app has no Open Mercato session: log in by scanning
/// the QR code from the backend, or by pasting its link (emulator, demo).
class ConnectScreen extends StatefulWidget {
  const ConnectScreen({
    super.key,
    required this.credentials,
    required this.client,
    required this.onConnected,
    this.openScanner,
  });

  final CredentialsStore credentials;
  final PairingClient client;

  /// Called after the session was stored.
  final void Function(OmSession session) onConnected;

  /// Opens the camera and returns the scanned text (overridable in tests).
  final Future<String?> Function(BuildContext context)? openScanner;

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  final _linkController = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _linkController.dispose();
    super.dispose();
  }

  Future<void> _scan() async {
    final open =
        widget.openScanner ??
        (context) => Navigator.of(context).push<String>(
          MaterialPageRoute(builder: (_) => const QrScanScreen()),
        );
    final raw = await open(context);
    if (raw != null && mounted) await _connect(raw);
  }

  Future<void> _connect(String raw) async {
    final link = PairingLink.tryParse(raw);
    if (link == null) {
      setState(
        () => _error =
            'To nie jest link logowania Open Mercato (openmercato-mobile://pair?…).',
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final session = await widget.client.pair(
        link,
        deviceId: await widget.credentials.deviceId(),
      );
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
            Text('Albo wklej link z kodu', style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            TextField(
              key: const Key('pairingLinkField'),
              controller: _linkController,
              enabled: !_busy,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                hintText: 'openmercato-mobile://pair?server=…&code=…',
              ),
              minLines: 1,
              maxLines: 3,
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              key: const Key('connectWithLinkButton'),
              onPressed: _busy ? null : () => _connect(_linkController.text),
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
