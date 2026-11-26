import 'dart:async';

import 'package:flutter/material.dart';
import 'package:om_offline_sync/om_offline_sync.dart';
import 'package:provider/provider.dart';

import '../../app/app_services.dart';
import '../../ui/formatting.dart';
import '../conflicts/conflict_sheet.dart';
import 'comments_controller.dart';

/// Create (commentId == null) or edit a customer comment. All writes are local
/// first; synchronization happens in the background.
class CommentEditScreen extends StatefulWidget {
  const CommentEditScreen({super.key, this.commentId, this.initialCustomerId});

  final String? commentId;
  final String? initialCustomerId;

  @override
  State<CommentEditScreen> createState() => _CommentEditScreenState();
}

class _CommentEditScreenState extends State<CommentEditScreen> {
  final _body = TextEditingController();
  String? _customerId;
  String? _lastSeenBody;
  StreamSubscription<CustomerComment?>? _commentSub;
  CustomerComment? _comment;
  bool _loaded = false;

  AppServices get _services => context.read<AppServices>();
  bool get _isNew => widget.commentId == null;

  @override
  void initState() {
    super.initState();
    _customerId = widget.initialCustomerId;
    if (widget.commentId != null) {
      _commentSub = context
          .read<AppServices>()
          .comments
          .watchById(widget.commentId!)
          .listen((comment) {
            // Text is updated here (not in build) to avoid mutating the
            // controller while the tree is building.
            if (comment != null) _syncText(comment);
            setState(() {
              _comment = comment;
              _loaded = true;
            });
          });
    }
  }

  @override
  void dispose() {
    _commentSub?.cancel();
    _body.dispose();
    super.dispose();
  }

  /// Refreshes the text field with new data unless the user is editing.
  void _syncText(CustomerComment comment) {
    if (_lastSeenBody == null || _body.text == _lastSeenBody) {
      _body.text = comment.body;
    }
    _lastSeenBody = comment.body;
  }

  Future<void> _save() async {
    final comments = _services.comments;
    try {
      if (_isNew) {
        if (_customerId == null) {
          showSnack(context, 'Wybierz klienta');
          return;
        }
        await comments.create(customerId: _customerId!, body: _body.text);
      } else {
        await comments.updateBody(widget.commentId!, _body.text);
      }
      if (!mounted) return;
      showSnack(context, 'Zapisano lokalnie — zostanie zsynchronizowane');
      Navigator.of(context).pop();
    } on StateError catch (e) {
      if (mounted) showSnack(context, 'Nie można zapisać: ${e.message}');
    }
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Usunąć komentarz?'),
        content: const Text(
          'Komentarz zniknie z listy od razu. Usunięcie na serwerze nastąpi '
          'podczas synchronizacji.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Anuluj'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Usuń'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _services.comments.delete(widget.commentId!);
    if (mounted) Navigator.of(context).pop();
  }

  void _simulateDeviceB() {
    final server = _services.fakeServer!;
    final current = server.find(customerCommentEntityType, widget.commentId!);
    if (current == null || current.isDeleted) {
      showSnack(context, 'Tego komentarza nie ma (jeszcze) na serwerze');
      return;
    }
    server.upsertExternal(customerCommentEntityType, widget.commentId!, {
      'body':
          '${current.fields['body']} '
          '[zmiana z urządzenia B ${formatTime(DateTime.now())}]',
    });
    showSnack(
      context,
      'Serwer: komentarz zmieniony przez „urządzenie B” (wersja '
      '${int.parse(current.version!) + 1})',
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isNew) return _buildNew(context);
    if (!_loaded) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final comment = _comment;
    if (comment == null) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('Komentarz został usunięty.')),
      );
    }
    return _buildExisting(context, comment);
  }

  Widget _buildNew(BuildContext context) {
    final customers = context.watch<CommentsController>().customers;
    return Scaffold(
      appBar: AppBar(title: const Text('Nowy komentarz')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          DropdownButtonFormField<String>(
            initialValue: _customerId,
            decoration: const InputDecoration(labelText: 'Klient'),
            items: [
              for (final c in customers)
                DropdownMenuItem(value: c.id, child: Text(c.displayName)),
            ],
            onChanged: (v) => setState(() => _customerId = v),
          ),
          const SizedBox(height: 16),
          _bodyField(),
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: _save,
            icon: const Icon(Icons.save_outlined),
            label: const Text('Zapisz'),
          ),
        ],
      ),
    );
  }

  Widget _buildExisting(BuildContext context, CustomerComment comment) {
    final services = context.read<AppServices>();
    final visual = syncStatusVisual(comment.syncStatus);
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(comment.customerName ?? 'Komentarz'),
        actions: [
          if (!comment.isDeleted)
            IconButton(
              tooltip: 'Usuń',
              onPressed: _delete,
              icon: const Icon(Icons.delete_outline),
            ),
          if (services.fakeServer != null)
            PopupMenuButton<String>(
              onSelected: (_) => _simulateDeviceB(),
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: 'deviceB',
                  child: Text('Symuluj zmianę z urządzenia B'),
                ),
              ],
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            children: [
              Icon(visual.icon, color: visual.color(scheme)),
              const SizedBox(width: 8),
              Text(visual.label),
            ],
          ),
          const SizedBox(height: 4),
          // Own line: OM versions are ISO timestamps and do not fit next to
          // the status. serverVersion is the last version confirmed by the
          // server, i.e. the base of local changes; while they are pending or
          // in conflict the server may already be newer.
          Text(
            comment.serverVersion == null
                ? 'nowa (brak na serwerze)'
                : comment.syncStatus == EntitySyncStatus.synced
                ? 'wersja serwera: ${comment.serverVersion}'
                : 'wersja bazowa: ${comment.serverVersion}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          Text(
            'ID: ${comment.id}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          Text(
            comment.authorUserId == null
                ? 'Autor: nadawany przez serwer przy synchronizacji'
                : 'Autor (author_user_id): ${shortId(comment.authorUserId!)}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          if (comment.syncStatus == EntitySyncStatus.conflict)
            _ConflictBanner(comment: comment),
          if (comment.syncStatus == EntitySyncStatus.error)
            _RejectedBanner(commentId: comment.id),
          if (comment.isDeleted)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text('Usunięty na tym urządzeniu (czeka na decyzję).'),
            )
          else ...[
            _bodyField(),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _save,
              icon: const Icon(Icons.save_outlined),
              label: const Text('Zapisz'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _bodyField() => TextField(
    controller: _body,
    minLines: 4,
    maxLines: 10,
    decoration: const InputDecoration(
      labelText: 'Treść komentarza',
      border: OutlineInputBorder(),
      alignLabelWithHint: true,
    ),
  );
}

class _ConflictBanner extends StatelessWidget {
  const _ConflictBanner({required this.comment});

  final CustomerComment comment;

  @override
  Widget build(BuildContext context) {
    final services = context.read<AppServices>();
    return StreamBuilder<SyncConflict?>(
      stream: services.engine.watchOpenConflictFor(
        customerCommentEntityType,
        comment.id,
      ),
      builder: (context, snapshot) {
        final conflict = snapshot.data;
        return Card(
          color: Colors.orange.shade50,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Ten komentarz został zmieniony na serwerze, zanim Twoja '
                  'zmiana dotarła. Twoje dane są bezpieczne — zdecyduj, '
                  'którą wersję zachować.',
                ),
                const SizedBox(height: 8),
                FilledButton.tonalIcon(
                  onPressed: conflict == null
                      ? null
                      : () => showConflictSheet(context, conflict, comment),
                  icon: const Icon(Icons.compare_arrows),
                  label: const Text('Rozwiąż konflikt'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _RejectedBanner extends StatelessWidget {
  const _RejectedBanner({required this.commentId});

  final String commentId;

  @override
  Widget build(BuildContext context) {
    final services = context.read<AppServices>();
    final scheme = Theme.of(context).colorScheme;
    return StreamBuilder<List<OutboxOperation>>(
      stream: services.engine.outbox.watchUnsettledFor(
        customerCommentEntityType,
        commentId,
      ),
      builder: (context, snapshot) {
        final failed = snapshot.data
            ?.where((o) => o.status == OutboxStatus.failed)
            .firstOrNull;
        return Card(
          color: scheme.errorContainer,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Serwer odrzucił zmianę: '
                  '${failed?.lastErrorMessage ?? failed?.lastErrorCode ?? '?'}'
                  '\nPopraw dane i zapisz ponownie albo odrzuć swoje zmiany.',
                  style: TextStyle(color: scheme.onErrorContainer),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed: () async {
                        await services.engine.retryFailed(
                          customerCommentEntityType,
                          commentId,
                        );
                        services.scheduler.requestSync();
                      },
                      child: const Text('Ponów wysyłkę'),
                    ),
                    OutlinedButton(
                      onPressed: () async {
                        await services.engine.discardLocalChanges(
                          customerCommentEntityType,
                          commentId,
                        );
                        services.scheduler.requestSync();
                      },
                      child: const Text('Odrzuć moje zmiany'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
