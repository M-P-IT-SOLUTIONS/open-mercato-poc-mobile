import 'package:flutter/material.dart';
import 'package:om_offline_sync/om_offline_sync.dart';
import 'package:provider/provider.dart';

import '../../app/app_services.dart';
import '../../ui/formatting.dart';

Future<void> showConflictSheet(
  BuildContext context,
  SyncConflict conflict,
  CustomerComment localComment,
) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) => Provider.value(
    value: context.read<AppServices>(),
    child: ConflictResolutionSheet(
      conflict: conflict,
      localComment: localComment,
    ),
  ),
);

/// Side-by-side comparison of the local and the server version with the two
/// resolution actions (decision D14).
class ConflictResolutionSheet extends StatelessWidget {
  const ConflictResolutionSheet({
    super.key,
    required this.conflict,
    required this.localComment,
  });

  final SyncConflict conflict;

  /// Current local state (may include edits made after the conflict).
  final CustomerComment localComment;

  @override
  Widget build(BuildContext context) {
    final services = context.read<AppServices>();
    final server = conflict.serverRecord == null
        ? null
        : RemoteRecord.fromJson(conflict.serverRecord!);
    final serverDeleted = server == null || server.isDeleted;
    final localDeleted = localComment.isDeleted;
    final localBody = localComment.body;
    final serverBody = server?.fields[CustomerCommentFields.body] as String?;

    Future<void> resolve(Future<void> Function(int) action, String msg) async {
      await action(conflict.id);
      services.scheduler.requestSync();
      if (context.mounted) {
        Navigator.of(context).pop();
        showSnack(context, msg);
      }
    }

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Konflikt wersji',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 4),
            Text(
              'Twoja zmiana bazowała na wersji, która w międzyczasie została '
              'zmieniona na serwerze. Nic nie zostało nadpisane.',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: 16),
            _VersionCard(
              title: 'Twoja wersja (na urządzeniu)',
              body: localDeleted ? null : localBody,
              deletedLabel: 'Usunięta na tym urządzeniu',
              meta: 'zmieniona ${formatDateTime(localComment.localUpdatedAt)}',
              highlight: localBody != serverBody,
            ),
            const SizedBox(height: 12),
            _VersionCard(
              title: 'Wersja z serwera',
              body: serverDeleted ? null : serverBody,
              deletedLabel: 'Usunięta na serwerze',
              meta: [
                'wersja ${conflict.serverVersion ?? '—'}',
                if (server?.updatedAt != null)
                  'zmieniona ${formatDateTime(server!.updatedAt!)}',
              ].join(' · '),
              highlight: localBody != serverBody,
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: () => resolve(
                services.engine.resolveKeepLocal,
                'Twoja wersja zostanie wysłana na serwer',
              ),
              icon: const Icon(Icons.phone_android),
              label: const Text('Zachowaj moją'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () => resolve(
                services.engine.resolveTakeServer,
                'Przyjęto wersję z serwera',
              ),
              icon: const Icon(Icons.cloud_download_outlined),
              label: const Text('Weź z serwera'),
            ),
          ],
        ),
      ),
    );
  }
}

class _VersionCard extends StatelessWidget {
  const _VersionCard({
    required this.title,
    required this.body,
    required this.deletedLabel,
    required this.meta,
    required this.highlight,
  });

  final String title;
  final String? body;
  final String deletedLabel;
  final String meta;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: highlight
              ? theme.colorScheme.tertiary
              : theme.colorScheme.outlineVariant,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            body == null
                ? Text(
                    deletedLabel,
                    style: const TextStyle(fontStyle: FontStyle.italic),
                  )
                : Text(body!),
            const SizedBox(height: 8),
            Text(meta, style: theme.textTheme.bodySmall),
          ],
        ),
      ),
    );
  }
}
