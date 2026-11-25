import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:om_offline_sync/om_offline_sync.dart';

import '../../app/app_services.dart';

/// Exposes sync state, outbox counters and connectivity to the UI.
class SyncController extends ChangeNotifier {
  SyncController(this._services) {
    _state = _services.engine.state;
    _online = _services.connectivity.isOnline;
    _subs.addAll([
      _services.engine.states.listen((s) {
        _state = s;
        notifyListeners();
      }),
      _services.engine.outbox.watchStats().listen((s) {
        _stats = s;
        notifyListeners();
      }),
      _services.engine.watchOpenConflicts().listen((c) {
        _openConflicts = c.length;
        notifyListeners();
      }),
      _services.connectivity.changes.listen((online) {
        _online = online;
        notifyListeners();
      }),
    ]);
  }

  final AppServices _services;
  final _subs = <StreamSubscription<Object?>>[];

  late SyncState _state;
  OutboxStats _stats = const OutboxStats();
  int _openConflicts = 0;
  late bool _online;

  SyncState get state => _state;
  OutboxStats get stats => _stats;
  int get openConflicts => _openConflicts;
  bool get deviceOnline => _online;
  bool get isSyncing => _state.phase == SyncPhase.syncing;

  /// Manual sync (ignores backoff).
  Future<SyncRunResult> syncNow() => _services.scheduler.syncNow();

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }
}
