import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:om_offline_sync/om_offline_sync.dart';

/// Comments list state (reads only from the local database).
class CommentsController extends ChangeNotifier {
  CommentsController({
    required CustomerCommentsRepository comments,
    required CustomersRepository customers,
  }) : _commentsRepo = comments {
    _customersSub = customers.watchAll().listen((c) {
      _customers = c;
      notifyListeners();
    });
    _listen();
  }

  final CustomerCommentsRepository _commentsRepo;
  StreamSubscription<List<CustomerComment>>? _commentsSub;
  StreamSubscription<List<CustomerRow>>? _customersSub;

  List<CustomerComment> _comments = const [];
  List<CustomerRow> _customers = const [];
  String? _customerFilter;
  bool _loaded = false;

  List<CustomerComment> get comments => _comments;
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
    _commentsSub?.cancel();
    _commentsSub = _commentsRepo.watchAll(customerId: _customerFilter).listen((
      n,
    ) {
      _comments = n;
      _loaded = true;
      notifyListeners();
    });
  }

  @override
  void dispose() {
    _commentsSub?.cancel();
    _customersSub?.cancel();
    super.dispose();
  }
}
