import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:om_offline_sync/om_offline_sync.dart';

/// Notes list state (reads only from the local database).
class NotesController extends ChangeNotifier {
  NotesController({
    required CustomerNotesRepository notes,
    required CustomersRepository customers,
  }) : _notesRepo = notes {
    _customersSub = customers.watchAll().listen((c) {
      _customers = c;
      notifyListeners();
    });
    _listen();
  }

  final CustomerNotesRepository _notesRepo;
  StreamSubscription<List<CustomerNote>>? _notesSub;
  StreamSubscription<List<CustomerRow>>? _customersSub;

  List<CustomerNote> _notes = const [];
  List<CustomerRow> _customers = const [];
  String? _customerFilter;
  bool _loaded = false;

  List<CustomerNote> get notes => _notes;
  List<CustomerRow> get customers => _customers;
  String? get customerFilter => _customerFilter;
  bool get loaded => _loaded;

  set customerFilter(String? id) {
    if (id == _customerFilter) return;
    _customerFilter = id;
    _listen();
    notifyListeners();
  }

  void _listen() {
    _notesSub?.cancel();
    _notesSub = _notesRepo.watchAll(customerId: _customerFilter).listen((n) {
      _notes = n;
      _loaded = true;
      notifyListeners();
    });
  }

  @override
  void dispose() {
    _notesSub?.cancel();
    _customersSub?.cancel();
    super.dispose();
  }
}
