import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../ui/formatting.dart';
import '../debug/debug_screen.dart';
import '../sync/sync_controller.dart';
import '../sync/sync_status_bar.dart';
import 'comment_edit_screen.dart';
import 'comments_controller.dart';

class CommentsListScreen extends StatelessWidget {
  const CommentsListScreen({super.key});

  Future<void> _sync(BuildContext context) async {
    final result = await context.read<SyncController>().syncNow();
    if (context.mounted) showSnack(context, describeSyncResult(result));
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<CommentsController>();
    final syncing = context.select<SyncController, bool>((s) => s.isSyncing);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Komentarze klientów'),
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
                  : controller.comments.isEmpty
                  ? ListView(
                      children: const [
                        SizedBox(height: 120),
                        Center(
                          child: Text(
                            'Brak komentarzy.\nPociągnij w dół, aby pobrać dane.',
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ],
                    )
                  : ListView.separated(
                      itemCount: controller.comments.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, i) {
                        final comment = controller.comments[i];
                        return ListTile(
                          title: Text(
                            comment.body,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${comment.isDeleted ? 'USUNIĘTY LOKALNIE · ' : ''}'
                            '${comment.customerName ?? 'Nieznany klient'} · '
                            '${formatDateTime(comment.localUpdatedAt)}',
                          ),
                          trailing: SyncStatusIcon(comment.syncStatus),
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) =>
                                  CommentEditScreen(commentId: comment.id),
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
                  builder: (_) => CommentEditScreen(
                    initialCustomerId: controller.customerFilter,
                  ),
                ),
              ),
        icon: const Icon(Icons.add),
        label: const Text('Nowy komentarz'),
      ),
    );
  }
}

class _CustomerFilter extends StatelessWidget {
  const _CustomerFilter(this.controller);

  final CommentsController controller;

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
