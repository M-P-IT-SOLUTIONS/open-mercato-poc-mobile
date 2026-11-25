import 'dart:async';

import 'package:clock/clock.dart';

import 'sync_engine.dart';
import 'sync_state.dart';

/// Decides WHEN to sync. Triggers:
/// * manual ([syncNow], ignores backoff),
/// * local change ([requestSync], debounced),
/// * connectivity regained (from the `connectivity` stream),
/// * periodic polling while in foreground (instead of push notifications),
/// * the earliest scheduled retry of a failed operation (backoff timer).
///
/// Connectivity is only a hint — the real check is the request itself.
/// Background execution (WorkManager/BGTaskScheduler) is out of PoC scope.
class SyncScheduler {
  SyncScheduler({
    required this.engine,
    Stream<bool>? connectivity,
    bool initiallyOnline = true,
    this.periodicInterval = const Duration(seconds: 60),
    this.debounce = const Duration(milliseconds: 800),
    Clock? clock,
  }) : _connectivity = connectivity,
       _online = initiallyOnline,
       _clock = clock ?? const Clock();

  final SyncEngine engine;
  final Stream<bool>? _connectivity;
  final Duration periodicInterval;
  final Duration debounce;
  final Clock _clock;

  bool _online;
  bool _started = false;
  Timer? _debounceTimer;
  Timer? _periodicTimer;
  Timer? _retryTimer;
  StreamSubscription<bool>? _connectivitySub;

  bool get isOnline => _online;

  void start() {
    if (_started) return;
    _started = true;
    _periodicTimer = Timer.periodic(periodicInterval, (_) => _autoSync());
    _connectivitySub = _connectivity?.listen((online) {
      final wasOnline = _online;
      _online = online;
      // Network is back: the cause of earlier failures is gone, so retry
      // queued operations now instead of waiting for their backoff.
      if (online && !wasOnline) requestSync(ignoreBackoff: true);
    });
    requestSync();
  }

  /// Debounced automatic sync (e.g. after a local write or app resume).
  void requestSync({bool ignoreBackoff = false}) {
    if (!_started) return;
    _ignoreBackoffOnNext |= ignoreBackoff;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(debounce, _autoSync);
  }

  bool _ignoreBackoffOnNext = false;

  /// Manual sync — runs even when connectivity reports offline.
  Future<SyncRunResult> syncNow() => _runAndPlan(ignoreBackoff: true);

  void _autoSync() {
    if (!_online) return;
    final ignoreBackoff = _ignoreBackoffOnNext;
    _ignoreBackoffOnNext = false;
    unawaited(_runAndPlan(ignoreBackoff: ignoreBackoff));
  }

  Future<SyncRunResult> _runAndPlan({required bool ignoreBackoff}) async {
    final result = await engine.syncNow(ignoreBackoff: ignoreBackoff);
    await _planRetry();
    return result;
  }

  Future<void> _planRetry() async {
    if (!_started) return;
    _retryTimer?.cancel();
    final next = await engine.nextRetryAt();
    if (next == null) return;
    var delay = next.difference(_clock.now());
    if (delay < const Duration(seconds: 1)) delay = const Duration(seconds: 1);
    _retryTimer = Timer(delay, _autoSync);
  }

  Future<void> dispose() async {
    _started = false;
    _debounceTimer?.cancel();
    _periodicTimer?.cancel();
    _retryTimer?.cancel();
    await _connectivitySub?.cancel();
  }
}
