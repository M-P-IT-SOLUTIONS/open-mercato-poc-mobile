import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:om_offline_sync/om_offline_sync.dart';
import 'package:test/test.dart';

/// Answers 401 to tokens it does not accept and records the tokens it saw.
class _AuthAdapter implements HttpClientAdapter {
  _AuthAdapter({required this.validToken});

  final String validToken;
  final List<String?> seenTokens = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final auth = options.headers['Authorization'] as String?;
    seenTokens.add(auth);
    if (auth != 'Bearer $validToken') {
      return ResponseBody.fromString(
        jsonEncode({
          'error': {'code': 'UNAUTHORIZED', 'message': 'expired'},
        }),
        401,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }
    return ResponseBody.fromString(
      jsonEncode({'items': [], 'nextCursor': null, 'hasMore': false}),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  test('401 is retried once with a refreshed token (ADR-0012)', () async {
    final adapter = _AuthAdapter(validToken: 'fresh');
    var refreshCalls = 0;
    final api = HttpSyncApi.create(
      baseUrl: 'http://om.test',
      tokenProvider: () async => 'expired',
      refreshAccessToken: () async {
        refreshCalls++;
        return 'fresh';
      },
      httpClientAdapter: adapter,
    );

    final page = await api.pull('customers.comment');

    expect(page.items, isEmpty);
    expect(refreshCalls, 1);
    expect(adapter.seenTokens, ['Bearer expired', 'Bearer fresh']);
  });

  test('failed refresh surfaces as SyncAuthException without a retry', () async {
    final adapter = _AuthAdapter(validToken: 'never');
    final api = HttpSyncApi.create(
      baseUrl: 'http://om.test',
      tokenProvider: () async => 'expired',
      refreshAccessToken: () async => null,
      httpClientAdapter: adapter,
    );

    await expectLater(
      api.pull('customers.comment'),
      throwsA(isA<SyncAuthException>()),
    );
    expect(adapter.seenTokens, ['Bearer expired']);
  });

  test('a refreshed token that is also rejected is not retried again', () async {
    final adapter = _AuthAdapter(validToken: 'never');
    var refreshCalls = 0;
    final api = HttpSyncApi.create(
      baseUrl: 'http://om.test',
      tokenProvider: () async => 'expired',
      refreshAccessToken: () async {
        refreshCalls++;
        return 'also-rejected';
      },
      httpClientAdapter: adapter,
    );

    await expectLater(
      api.pull('customers.comment'),
      throwsA(isA<SyncAuthException>()),
    );
    expect(refreshCalls, 1);
    expect(adapter.seenTokens, ['Bearer expired', 'Bearer also-rejected']);
  });

  test('without a refresher a 401 is reported as before', () async {
    final adapter = _AuthAdapter(validToken: 'never');
    final api = HttpSyncApi.create(
      baseUrl: 'http://om.test',
      tokenProvider: () async => 'expired',
      httpClientAdapter: adapter,
    );

    await expectLater(
      api.pull('customers.comment'),
      throwsA(isA<SyncAuthException>()),
    );
    expect(adapter.seenTokens, ['Bearer expired']);
  });
}
