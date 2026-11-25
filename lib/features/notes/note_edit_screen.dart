import 'dart:async';

import 'package:flutter/material.dart';
import 'package:om_offline_sync/om_offline_sync.dart';
import 'package:provider/provider.dart';

import '../../app/app_services.dart';
import '../../ui/formatting.dart';
import '../conflicts/conflict_sheet.dart';
import 'notes_controller.dart';

/// Create (noteId == null) or edit a customer note. All writes are local
/// first; synchronization happens in the background.
class NoteEditScreen extends StatefulWidget {
  const NoteEditScreen({super.key, this.noteId, this.initialCustomerId});

  final String? noteId;
  final String? initialCustomerId;

  @override
  State<NoteEditScreen> createState() => _NoteEditScreenState();
}

class _NoteEditScreenState extends State<NoteEditScreen> {
  final _body = TextEditingController();
  String? _customerId;
  String? _lastSeenBody;
  StreamSubscription<CustomerNote?>? _noteSub;
  CustomerNote? _note;
  bool _loaded = false;

  AppServices get _services => context.read<AppServices>();
  bool get _isNew => widget.noteId == null;

  @override
  void initState() {
    super.initState();
    _customerId = widget.initialCustomerId;
    if (widget.noteId != null) {
      _noteSub = context
          .read<AppServices>()
          .notes
          .watchById(widget.noteId!)
          .listen((note) {
            // Text is updated here (not in build) to avoid mutating the
            // controller while the tree is building.
            if (note != null) _syncText(note);
            setState(() {
              _note = note;
              _loaded = true;
            });
          });
    }
  }

  @override
  void dispose() {
    _noteSub?.cancel();
    _body.dispose();
    super.dispose();
  }

  /// Refreshes the text field with new data unless the user is editing.
  void _syncText(CustomerNote note) {
    if (_lastSeenBody == null || _body.text == _lastSeenBody) {
      _body.text = note.body;
    }
    _lastSeenBody = note.body;
  }

  Future<void> _save() async {
    final notes = _services.notes;
    try {
      if (_isNew) {
        if (_customerId == null) {
          showSnack(context, 'Wybierz klienta');
          return;
        }
        await notes.create(customerId: _customerId!, body: _body.text);
      } else {
        await notes.updateBody(widget.noteId!, _body.text);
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
        title: const Text('Usunąć notatkę?'),
        content: const Text(
          'Notatka zniknie z listy od razu. Usunięcie na serwerze nastąpi '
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
    await _services.notes.delete(widget.noteId!);
    if (mounted) Navigator.of(context).pop();
  }

  void _simulateDeviceB() {
    final server = _services.fakeServer!;
    final current = server.find(customerNoteEntityType, widget.noteId!);
    if (current == null || current.isDeleted) {
      showSnack(context, 'Tej notatki nie ma (jeszcze) na serwerze');
      return;
    }
    server.upsertExternal(customerNoteEntityType, widget.noteId!, {
      'body':
          '${current.fields['body']} '
          '[zmiana z urządzenia B ${formatTime(DateTime.now())}]',
    });
    showSnack(
      context,
      'Serwer: notatka zmieniona przez „urządzenie B” (wersja '
      '${int.parse(current.version!) + 1})',
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isNew) return _buildNew(context);
    if (!_loaded) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final note = _note;
    if (note == null) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('Notatka została usunięta.')),
      );
    }
    return _buildExisting(context, note);
  }

  Widget _buildNew(BuildContext context) {
    final customers = context.watch<NotesController>().customers;
    return Scaffold(
      appBar: AppBar(title: const Text('Nowa notatka')),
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

  Widget _buildExisting(BuildContext context, CustomerNote note) {
    final services = context.read<AppServices>();
    final visual = syncStatusVisual(note.syncStatus);
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(note.customerName ?? 'Notatka'),
        actions: [
          if (!note.isDeleted)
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
              const Spacer(),
              Text(
                note.serverVersion == null
                    ? 'nowa (brak na serwerze)'
                    : 'wersja serwera: ${note.serverVersion}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text('ID: ${note.id}', style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 12),
          if (note.syncStatus == EntitySyncStatus.conflict)
            _ConflictBanner(note: note),
          if (note.syncStatus == EntitySyncStatus.error)
            _RejectedBanner(noteId: note.id),
          if (note.isDeleted)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text('Usunięta na tym urządzeniu (czeka na decyzję).'),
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
      labelText: 'Treść notatki',
      border: OutlineInputBorder(),
      alignLabelWithHint: true,
    ),
  );
}

class _ConflictBanner extends StatelessWidget {
  const _ConflictBanner({required this.note});

  final CustomerNote note;

  @override
  Widget build(BuildContext context) {
    final services = context.read<AppServices>();
    return StreamBuilder<SyncConflict?>(
      stream: services.engine.watchOpenConflictFor(
        customerNoteEntityType,
        note.id,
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
                  'Ta notatka została zmieniona na serwerze, zanim Twoja '
                  'zmiana dotarła. Twoje dane są bezpieczne — zdecyduj, '
                  'którą wersję zachować.',
                ),
                const SizedBox(height: 8),
                FilledButton.tonalIcon(
                  onPressed: conflict == null
                      ? null
                      : () => showConflictSheet(context, conflict, note),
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
  const _RejectedBanner({required this.noteId});

  final String noteId;

  @override
  Widget build(BuildContext context) {
    final services = context.read<AppServices>();
    final scheme = Theme.of(context).colorScheme;
    return StreamBuilder<List<OutboxOperation>>(
      stream: services.engine.outbox.watchUnsettledFor(
        customerNoteEntityType,
        noteId,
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
                          customerNoteEntityType,
                          noteId,
                        );
                        services.scheduler.requestSync();
                      },
                      child: const Text('Ponów wysyłkę'),
                    ),
                    OutlinedButton(
                      onPressed: () async {
                        await services.engine.discardLocalChanges(
                          customerNoteEntityType,
                          noteId,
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
