import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../ui/formatting.dart';
import '../debug/debug_screen.dart';
import '../sync/sync_controller.dart';
import '../sync/sync_status_bar.dart';
import 'note_edit_screen.dart';
import 'notes_controller.dart';

class NotesListScreen extends StatelessWidget {
  const NotesListScreen({super.key});

  Future<void> _sync(BuildContext context) async {
    final result = await context.read<SyncController>().syncNow();
    if (context.mounted) showSnack(context, describeSyncResult(result));
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<NotesController>();
    final syncing = context.select<SyncController, bool>((s) => s.isSyncing);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Notatki klientów'),
        actions: [
          IconButton(
            tooltip: 'Synchronizuj',
            onPressed: syncing ? null : () => _sync(context),
            icon: const Icon(Icons.sync),
          ),
          IconButton(
            tooltip: 'Narzędzia demo',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const DebugScreen()),
            ),
            icon: const Icon(Icons.tune),
          ),
        ],
      ),
      body: Column(
        children: [
          const SyncStatusBar(),
          if (controller.customers.isNotEmpty) _CustomerFilter(controller),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () => _sync(context),
              child: !controller.loaded
                  ? const Center(child: CircularProgressIndicator())
                  : controller.notes.isEmpty
                  ? ListView(
                      children: const [
                        SizedBox(height: 120),
                        Center(
                          child: Text(
                            'Brak notatek.\nPociągnij w dół, aby pobrać dane.',
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ],
                    )
                  : ListView.separated(
                      itemCount: controller.notes.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, i) {
                        final note = controller.notes[i];
                        return ListTile(
                          title: Text(
                            note.body,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${note.isDeleted ? 'USUNIĘTA LOKALNIE · ' : ''}'
                            '${note.customerName ?? 'Nieznany klient'} · '
                            '${formatDateTime(note.localUpdatedAt)}',
                          ),
                          trailing: SyncStatusIcon(note.syncStatus),
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => NoteEditScreen(noteId: note.id),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: controller.customers.isEmpty
            ? null
            : () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => NoteEditScreen(
                    initialCustomerId: controller.customerFilter,
                  ),
                ),
              ),
        icon: const Icon(Icons.add),
        label: const Text('Nowa notatka'),
      ),
    );
  }
}

class _CustomerFilter extends StatelessWidget {
  const _CustomerFilter(this.controller);

  final NotesController controller;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 52,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilterChip(
              label: const Text('Wszyscy'),
              selected: controller.customerFilter == null,
              onSelected: (_) => controller.customerFilter = null,
            ),
          ),
          for (final c in controller.customers)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilterChip(
                label: Text(c.displayName),
                selected: controller.customerFilter == c.id,
                onSelected: (_) => controller.customerFilter = c.id,
              ),
            ),
        ],
      ),
    );
  }
}
