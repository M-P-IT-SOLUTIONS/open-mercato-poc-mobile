import 'contract.dart';
import 'sync_api.dart';

/// Decorator remembering the last push batch so it can be re-sent verbatim.
///
/// Used by the demo (scenario step 9: "resend the same requests and verify
/// there are no duplicates").
class ReplayableSyncApi implements SyncApi {
  ReplayableSyncApi(this.inner);

  final SyncApi inner;
  List<PushOperation>? _lastPush;

  List<PushOperation>? get lastPush => _lastPush;

  @override
  Future<PushResponse> push(List<PushOperation> operations) {
    _lastPush = List.unmodifiable(operations);
    return inner.push(operations);
  }

  @override
  Future<PullPage> pull(String entityType, {String? cursor, int limit = 100}) =>
      inner.pull(entityType, cursor: cursor, limit: limit);

  /// Sends the last batch again (same `opId`s). Returns `null` if nothing
  /// was sent yet. The response is NOT applied to the local database.
  Future<PushResponse?> replayLastPush() async {
    final last = _lastPush;
    if (last == null) return null;
    return inner.push(last);
  }
}
