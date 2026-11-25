import 'package:flutter/material.dart';
import 'package:om_offline_sync/om_offline_sync.dart';
import 'package:provider/provider.dart';

import '../../ui/formatting.dart';
import 'sync_controller.dart';

/// Banner with the current synchronization state.
class SyncStatusBar extends StatelessWidget {
  const SyncStatusBar({super.key});

  @override
  Widget build(BuildContext context) {
    final sync = context.watch<SyncController>();
    final scheme = Theme.of(context).colorScheme;
    final stats = sync.stats;
    final state = sync.state;

    final (IconData icon, String text, Color bg, Color fg) = switch (true) {
      _ when sync.isSyncing => (
        Icons.sync,
        'Synchronizacja…',
        scheme.secondaryContainer,
        scheme.onSecondaryContainer,
      ),
      _ when !sync.deviceOnline => (
        Icons.wifi_off,
        'Brak internetu — pracujesz lokalnie',
        scheme.surfaceContainerHighest,
        scheme.onSurface,
      ),
      _ when state.phase == SyncPhase.authRequired => (
        Icons.lock_outline,
        'Wymagane ponowne logowanie (token w Narzędziach)',
        scheme.errorContainer,
        scheme.onErrorContainer,
      ),
      _ when state.phase == SyncPhase.offline => (
        Icons.cloud_off,
        'Serwer nieosiągalny — ponowimy automatycznie',
        scheme.surfaceContainerHighest,
        scheme.onSurface,
      ),
      _ when state.phase == SyncPhase.error => (
        Icons.error_outline,
        'Błąd synchronizacji: ${state.lastError ?? '?'}',
        scheme.errorContainer,
        scheme.onErrorContainer,
      ),
      _ when sync.openConflicts > 0 => (
        Icons.warning_amber_rounded,
        'Konflikty do rozwiązania: ${sync.openConflicts}',
        Colors.orange.shade100,
        Colors.orange.shade900,
      ),
      _ when stats.failed > 0 => (
        Icons.report_gmailerrorred,
        'Zmiany odrzucone przez serwer: ${stats.failed}',
        scheme.errorContainer,
        scheme.onErrorContainer,
      ),
      _ when stats.waiting > 0 => (
        Icons.cloud_upload_outlined,
        'Zmiany w kolejce: ${stats.waiting}',
        scheme.tertiaryContainer,
        scheme.onTertiaryContainer,
      ),
      _ => (
        Icons.cloud_done_outlined,
        state.lastSyncedAt == null
            ? 'Jeszcze nie synchronizowano'
            : 'Zsynchronizowano o ${formatTime(state.lastSyncedAt!)}',
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
      ),
    };

    final queued = stats.waiting;
    return Material(
      color: bg,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            if (sync.isSyncing)
              SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2, color: fg),
              )
            else
              Icon(icon, size: 18, color: fg),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                text,
                style: TextStyle(color: fg),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (queued > 0 && !text.startsWith('Zmiany w kolejce'))
              Chip(
                visualDensity: VisualDensity.compact,
                label: Text('w kolejce: $queued'),
              ),
          ],
        ),
      ),
    );
  }
}
