import '../api/contract.dart';
import '../api/sync_api.dart';
import 'fake_open_mercato_server.dart';

/// Simulated network conditions.
enum FakeNetworkMode { online, offline, serverError, unauthorized }

/// [SyncApi] backed by [FakeOpenMercatoServer] with failure injection.
class FakeSyncApi implements SyncApi {
  FakeSyncApi(this.server, {this.latency = Duration.zero, this.isReachable});

  final FakeOpenMercatoServer server;
  Duration latency;

  /// Real device connectivity (e.g. airplane mode) — `false` means offline.
  bool Function()? isReachable;

  FakeNetworkMode mode = FakeNetworkMode.online;

  /// Number of upcoming pushes whose operations are APPLIED on the server but
  /// whose response is "lost" (client sees a network error).
  int dropNextPushResponses = 0;

  /// Test hook awaited before the server applies a pushed batch.
  Future<void> Function(List<PushOperation> operations)? beforePush;

  int pushCalls = 0;
  int pullCalls = 0;

  @override
  Future<PushResponse> push(List<PushOperation> operations) async {
    pushCalls++;
    await _transport();
    await beforePush?.call(operations);
    final results = [for (final op in operations) server.applyOperation(op)];
    if (dropNextPushResponses > 0) {
      dropNextPushResponses--;
      throw const SyncNetworkException('Response lost (simulated)');
    }
    return PushResponse(results);
  }

  @override
  Future<PullPage> pull(
    String entityType, {
    String? cursor,
    int limit = 100,
  }) async {
    pullCalls++;
    await _transport();
    return server.pull(entityType, cursor: cursor, limit: limit);
  }

  Future<void> _transport() async {
    if (latency > Duration.zero) await Future<void>.delayed(latency);
    if (isReachable?.call() == false) {
      throw const SyncNetworkException('No connectivity');
    }
    switch (mode) {
      case FakeNetworkMode.online:
        return;
      case FakeNetworkMode.offline:
        throw const SyncNetworkException('Server unreachable (simulated)');
      case FakeNetworkMode.serverError:
        throw const SyncServerException(
          'Service unavailable (simulated)',
          statusCode: 503,
        );
      case FakeNetworkMode.unauthorized:
        throw const SyncAuthException(
          'Token expired (simulated)',
          statusCode: 401,
        );
    }
  }
}
