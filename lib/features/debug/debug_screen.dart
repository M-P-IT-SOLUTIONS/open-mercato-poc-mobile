import 'package:flutter/material.dart';
import 'package:om_offline_sync/om_offline_sync.dart';
import 'package:provider/provider.dart';

import '../../app/app_services.dart';
import '../../app/fake_backend.dart';
import '../../ui/formatting.dart';
import '../sync/sync_controller.dart';

/// Demo tools: failure injection (fake backend), replay of the last batch
/// (idempotency check), outbox inspection, token and demo reset.
class DebugScreen extends StatefulWidget {
  const DebugScreen({super.key});

  @override
  State<DebugScreen> createState() => _DebugScreenState();
}

class _DebugScreenState extends State<DebugScreen> {
  final _token = TextEditingController();

  AppServices get _services => context.read<AppServices>();

  @override
  void initState() {
    super.initState();
    context.read<AppServices>().credentials.readToken().then((t) {
      if (mounted) _token.text = t ?? '';
    });
  }

  @override
  void dispose() {
    _token.dispose();
    super.dispose();
  }

  Future<void> _replay() async {
    final server = _services.fakeServer;
    final before = server?.list(customerCommentEntityType).length;
    try {
      final response = await _services.api.replayLastPush();
      if (!mounted) return;
      if (response == null) {
        showSnack(context, 'Nic jeszcze nie wysłano');
        return;
      }
      final after = server?.list(customerCommentEntityType).length;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Ponowione żądanie push'),
          content: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final r in response.results)
                  Text(
                    '• op ${shortId(r.opId)}: ${r.status.name}'
                    '${r.replayed ? ' (replayed — nie wykonano ponownie)' : ''}',
                  ),
                if (before != null) ...[
                  const SizedBox(height: 12),
                  Text('Komentarzy na serwerze: przed $before, po $after'),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('OK'),
            ),
          ],
        ),
      );
    } on SyncApiException catch (e) {
      if (mounted) showSnack(context, 'Błąd: ${e.message}');
    }
  }

  void _addCommentAsDeviceB() {
    final server = _services.fakeServer!;
    final customers = server.list(customerEntityType);
    if (customers.isEmpty) return;
    final id = _services.engine.outbox.newOpId();
    server.upsertExternal(customerCommentEntityType, id, {
      'customerId': customers.first.id,
      'body': 'Komentarz dodany z urządzenia B o ${formatTime(DateTime.now())}',
      CustomerCommentFields.authorUserId: deviceBUserId,
    });
    setState(() {});
    showSnack(
      context,
      'Dodano komentarz na serwerze — zsynchronizuj, by go pobrać',
    );
  }

  Future<void> _resetDemo() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Zresetować dane demo?'),
        content: const Text(
          'Usuwa lokalną bazę (w tym niewysłane zmiany) i przywraca dane '
          'startowe serwera fake.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Anuluj'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Resetuj'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _services.resetDemo();
    await _services.scheduler.syncNow();
    if (mounted) showSnack(context, 'Dane demo przywrócone');
  }

  /// Logout: forgets the session and local data, back to the QR "Connect" screen.
  Future<void> _confirmDisconnect(AppServices services) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Rozłączyć to urządzenie?'),
        content: const Text(
          'Aplikacja zapomni sesję i usunie dane z telefonu. Niewysłane zmiany '
          'przepadną. Żeby znów się połączyć, zeskanujesz nowy kod QR.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Anuluj'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Rozłącz'),
          ),
        ],
      ),
    );
    if (ok == true) await services.disconnect?.call();
  }

  @override
  Widget build(BuildContext context) {
    final services = context.read<AppServices>();
    final sync = context.watch<SyncController>();
    final fake = services.fakeApi;
    final server = services.fakeServer;
    final textTheme = Theme.of(context).textTheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Narzędzia demo')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Połączenie', style: textTheme.titleMedium),
          const SizedBox(height: 8),
          Text('Backend: ${services.config.backendLabel}'),
          Text('Sieć urządzenia: ${sync.deviceOnline ? 'online' : 'offline'}'),
          Text('Stan synchronizacji: ${sync.state.phase.name}'),
          if (sync.state.lastResult != null)
            Text('Ostatni cykl: ${describeSyncResult(sync.state.lastResult!)}'),
          if (!services.config.isFake) ...[
            const SizedBox(height: 8),
            TextField(
              controller: _token,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Token API Open Mercato',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            FilledButton(
              onPressed: () async {
                await services.credentials.writeToken(_token.text.trim());
                services.scheduler.requestSync();
                if (context.mounted) showSnack(context, 'Token zapisany');
              },
              child: const Text('Zapisz token'),
            ),
            if (services.disconnect != null) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                key: const Key('disconnectButton'),
                onPressed: () => _confirmDisconnect(services),
                icon: const Icon(Icons.logout),
                label: const Text('Rozłącz to urządzenie'),
              ),
            ],
          ],
          if (fake != null && server != null) ...[
            const Divider(height: 32),
            Text('Symulacja serwera (fake)', style: textTheme.titleMedium),
            const SizedBox(height: 8),
            SegmentedButton<FakeNetworkMode>(
              segments: const [
                ButtonSegment(value: FakeNetworkMode.online, label: Text('OK')),
                ButtonSegment(
                  value: FakeNetworkMode.offline,
                  label: Text('Offline'),
                ),
                ButtonSegment(
                  value: FakeNetworkMode.serverError,
                  label: Text('503'),
                ),
                ButtonSegment(
                  value: FakeNetworkMode.unauthorized,
                  label: Text('401'),
                ),
              ],
              selected: {fake.mode},
              onSelectionChanged: (s) => setState(() => fake.mode = s.first),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () => setState(() => fake.dropNextPushResponses++),
              icon: const Icon(Icons.call_missed_outgoing),
              label: Text(
                'Zgub odpowiedź na następny push'
                '${fake.dropNextPushResponses > 0 ? ' (${fake.dropNextPushResponses})' : ''}',
              ),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _addCommentAsDeviceB,
              icon: const Icon(Icons.devices_other),
              label: const Text('Dodaj komentarz jako urządzenie B'),
            ),
            const SizedBox(height: 8),
            Text(
              'Serwer: komentarzy ${server.list(customerCommentEntityType).length}, '
              'przetworzonych operacji ${server.processedOperationCount}',
              style: textTheme.bodySmall,
            ),
          ],
          const Divider(height: 32),
          Text('Idempotencja', style: textTheme.titleMedium),
          const SizedBox(height: 8),
          FilledButton.tonalIcon(
            onPressed: _replay,
            icon: const Icon(Icons.replay),
            label: const Text('Wyślij ponownie ostatnią paczkę'),
          ),
          const Divider(height: 32),
          Text('Kolejka operacji (outbox)', style: textTheme.titleMedium),
          StreamBuilder<List<OutboxOperation>>(
            stream: services.engine.outbox.watchRecent(limit: 50),
            builder: (context, snapshot) {
              final ops = snapshot.data ?? const [];
              if (ops.isEmpty) {
                return const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text('Pusta'),
                );
              }
              return Column(
                children: [
                  for (final op in ops)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Text('#${op.seq}'),
                      title: Text(
                        '${opTypeLabel(op.opType)} · '
                        '${outboxStatusLabel(op.status)}',
                      ),
                      subtitle: Text(
                        'op ${shortId(op.opId)} · komentarz ${shortId(op.entityId)}'
                        ' · baza ${op.baseVersion ?? '—'} · próby ${op.attempts}'
                        '${op.nextAttemptAt != null ? ' · następna ${formatTime(op.nextAttemptAt!)}' : ''}'
                        '${op.lastErrorCode != null ? '\n${op.lastErrorCode}: ${op.lastErrorMessage ?? ''}' : ''}',
                      ),
                    ),
                ],
              );
            },
          ),
          const Divider(height: 32),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: _resetDemo,
            icon: const Icon(Icons.restart_alt),
            label: const Text('Resetuj dane demo'),
          ),
        ],
      ),
    );
  }
}
