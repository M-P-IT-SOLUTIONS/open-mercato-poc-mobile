import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';

/// Device connectivity as a simple online/offline flag.
///
/// Only a hint for the scheduler (e.g. "network came back → sync now");
/// the real reachability check is the HTTP request itself.
abstract class ConnectivityMonitor {
  bool get isOnline;
  Stream<bool> get changes;
  Future<void> start();
  Future<void> dispose();
}

class PlatformConnectivityMonitor implements ConnectivityMonitor {
  PlatformConnectivityMonitor([Connectivity? connectivity])
    : _connectivity = connectivity ?? Connectivity();

  final Connectivity _connectivity;
  final _controller = StreamController<bool>.broadcast();
  StreamSubscription<List<ConnectivityResult>>? _sub;
  bool _online = true;

  @override
  bool get isOnline => _online;

  @override
  Stream<bool> get changes => _controller.stream;

  @override
  Future<void> start() async {
    _online = _isOnline(await _connectivity.checkConnectivity());
    _sub = _connectivity.onConnectivityChanged.listen((results) {
      final online = _isOnline(results);
      if (online == _online) return;
      _online = online;
      _controller.add(online);
    });
  }

  static bool _isOnline(List<ConnectivityResult> results) =>
      results.any((r) => r != ConnectivityResult.none);

  @override
  Future<void> dispose() async {
    await _sub?.cancel();
    await _controller.close();
  }
}

/// Manually controlled monitor (tests, desktop).
class ManualConnectivityMonitor implements ConnectivityMonitor {
  ManualConnectivityMonitor({bool online = true}) : _online = online;

  final _controller = StreamController<bool>.broadcast();
  bool _online;

  @override
  bool get isOnline => _online;

  set online(bool value) {
    if (value == _online) return;
    _online = value;
    _controller.add(value);
  }

  @override
  Stream<bool> get changes => _controller.stream;

  @override
  Future<void> start() async {}

  @override
  Future<void> dispose() => _controller.close();
}
