import 'package:flutter/material.dart';
import 'package:om_offline_sync/om_offline_sync.dart';

String _two(int v) => v.toString().padLeft(2, '0');

String formatTime(DateTime t) {
  final l = t.toLocal();
  return '${_two(l.hour)}:${_two(l.minute)}:${_two(l.second)}';
}

String formatDateTime(DateTime t) {
  final l = t.toLocal();
  return '${_two(l.day)}.${_two(l.month)} ${_two(l.hour)}:${_two(l.minute)}';
}

String shortId(String id) => id.length <= 8 ? id : id.substring(0, 8);

/// Icon + label for an entity sync status.
({IconData icon, String label, Color Function(ColorScheme) color})
syncStatusVisual(EntitySyncStatus status) => switch (status) {
  EntitySyncStatus.synced => (
    icon: Icons.cloud_done_outlined,
    label: 'Zsynchronizowano',
    color: (c) => c.primary,
  ),
  EntitySyncStatus.pending => (
    icon: Icons.cloud_upload_outlined,
    label: 'Czeka na wysłanie',
    color: (c) => c.tertiary,
  ),
  EntitySyncStatus.conflict => (
    icon: Icons.warning_amber_rounded,
    label: 'Konflikt',
    color: (_) => Colors.orange.shade800,
  ),
  EntitySyncStatus.error => (
    icon: Icons.error_outline,
    label: 'Odrzucone przez serwer',
    color: (c) => c.error,
  ),
};

class SyncStatusIcon extends StatelessWidget {
  const SyncStatusIcon(this.status, {super.key});

  final EntitySyncStatus status;

  @override
  Widget build(BuildContext context) {
    final v = syncStatusVisual(status);
    return Tooltip(
      message: v.label,
      child: Icon(v.icon, color: v.color(Theme.of(context).colorScheme)),
    );
  }
}

String opTypeLabel(OpType t) => switch (t) {
  OpType.create => 'utworzenie',
  OpType.update => 'edycja',
  OpType.delete => 'usunięcie',
};

String outboxStatusLabel(OutboxStatus s) => switch (s) {
  OutboxStatus.pending => 'oczekuje',
  OutboxStatus.inFlight => 'w trakcie',
  OutboxStatus.done => 'wysłana',
  OutboxStatus.failed => 'odrzucona',
  OutboxStatus.conflict => 'konflikt',
  OutboxStatus.discarded => 'porzucona',
};

void showSnack(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

String describeSyncResult(SyncRunResult r) {
  final parts = <String>[
    if (r.applied > 0) 'wysłano: ${r.applied}',
    if (r.replayed > 0) 'powtórzone: ${r.replayed}',
    if (r.conflicts > 0) 'konflikty: ${r.conflicts}',
    if (r.rejected > 0) 'odrzucone: ${r.rejected}',
    if (r.pulled > 0) 'pobrano: ${r.pulled}',
  ];
  final head = switch (r.outcome) {
    SyncOutcome.success => 'Synchronizacja zakończona',
    SyncOutcome.offline => 'Brak połączenia z serwerem',
    SyncOutcome.authRequired => 'Wymagane ponowne logowanie',
    SyncOutcome.serverError => 'Błąd serwera — ponowimy później',
    SyncOutcome.error => 'Błąd synchronizacji',
  };
  return parts.isEmpty ? head : '$head (${parts.join(', ')})';
}
