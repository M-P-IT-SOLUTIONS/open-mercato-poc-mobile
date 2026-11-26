import 'dart:math';

import 'package:dio/dio.dart';
import 'package:om_offline_sync/om_offline_sync.dart';
import 'package:test/test.dart';

void main() {
  group('BackoffPolicy', () {
    test('doubles from 2 s and caps at 5 min', () {
      final policy = BackoffPolicy(jitter: 0);
      expect(policy.delayFor(1), const Duration(seconds: 2));
      expect(policy.delayFor(2), const Duration(seconds: 4));
      expect(policy.delayFor(3), const Duration(seconds: 8));
      expect(policy.delayFor(20), const Duration(minutes: 5));
    });

    test('jitter adds at most 20%', () {
      final policy = BackoffPolicy(random: Random(1));
      for (var i = 0; i < 50; i++) {
        final d = policy.delayFor(3);
        expect(d.inMilliseconds, inInclusiveRange(8000, 9600));
      }
    });
  });

  group('wire contract', () {
    test('PushOperation round trip', () {
      final op = PushOperation(
        opId: 'op-1',
        opType: OpType.update,
        entityType: customerCommentEntityType,
        entityId: 'n-1',
        baseVersion: '3',
        payload: const {'body': 'x'},
        clientTimestamp: DateTime.utc(2026, 11, 25, 10),
      );
      final json = op.toJson();
      expect(json['opType'], 'update');
      expect(json['clientTimestamp'], '2026-11-25T10:00:00.000Z');
      final back = PushOperation.fromJson(json);
      expect(back.baseVersion, '3');
      expect(back.payload, {'body': 'x'});
    });

    test('OperationResult parses conflict with server record', () {
      final result = OperationResult.fromJson({
        'opId': 'op-1',
        'status': 'conflict',
        'serverVersion': 5,
        'serverRecord': {
          'id': 'n-1',
          'version': 5,
          'updatedAt': '2026-11-25T10:00:00Z',
          'deletedAt': null,
          'body': 'server',
          'customerId': 'c-1',
        },
        'error': {'code': 'VERSION_CONFLICT', 'message': 'Version mismatch'},
      });
      expect(result.status, OperationStatus.conflict);
      expect(result.serverVersion, '5');
      expect(result.serverRecord!.version, '5');
      expect(result.serverRecord!.fields, {
        'body': 'server',
        'customerId': 'c-1',
      });
      expect(result.error!.code, 'VERSION_CONFLICT');
      expect(result.replayed, isFalse);
    });
  });

  group('HTTP error classification', () {
    DioException http(int status, {Map<String, List<String>>? headers}) {
      final options = RequestOptions(path: '/x');
      return DioException.badResponse(
        statusCode: status,
        requestOptions: options,
        response: Response(
          requestOptions: options,
          statusCode: status,
          headers: Headers.fromMap(headers ?? {}),
          data: {
            'error': {'code': 'E', 'message': 'm'},
          },
        ),
      );
    }

    test('maps status codes to error classes', () {
      expect(HttpSyncApi.mapDioException(http(401)), isA<SyncAuthException>());
      expect(HttpSyncApi.mapDioException(http(403)), isA<SyncAuthException>());
      expect(
        HttpSyncApi.mapDioException(http(422)),
        isA<SyncBadRequestException>(),
      );
      final server = HttpSyncApi.mapDioException(
        http(
          503,
          headers: {
            'retry-after': ['30'],
          },
        ),
      );
      expect(server, isA<SyncServerException>());
      expect(
        (server as SyncServerException).retryAfter,
        const Duration(seconds: 30),
      );
      expect(
        HttpSyncApi.mapDioException(
          DioException.connectionError(
            requestOptions: RequestOptions(path: '/x'),
            reason: 'offline',
          ),
        ),
        isA<SyncNetworkException>(),
      );
    });
  });
}
