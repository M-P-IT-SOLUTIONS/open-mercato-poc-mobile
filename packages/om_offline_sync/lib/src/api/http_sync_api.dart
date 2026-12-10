import 'package:dio/dio.dart';

import 'contract.dart';
import 'sync_api.dart';

/// Returns the current access token (or `null` when not logged in).
typedef TokenProvider = Future<String?> Function();

/// Obtains a new access token after a `401` (e.g. with a refresh token), or
/// returns `null` when the session cannot be renewed.
typedef AccessTokenRefresher = Future<String?> Function();

/// [SyncApi] talking to the Open Mercato mobile integration module over HTTP.
///
/// Tenant / organization are never sent by the client — the server derives
/// them from the token.
class HttpSyncApi implements SyncApi {
  HttpSyncApi(
    this._dio, {
    this.pushPath = '/api/mobile_sync/push',
    this.pullPath = '/api/mobile_sync/pull',
  });

  factory HttpSyncApi.create({
    required String baseUrl,
    required TokenProvider tokenProvider,
    String pushPath = '/api/mobile_sync/push',
    String pullPath = '/api/mobile_sync/pull',
    Duration timeout = const Duration(seconds: 15),
    AccessTokenRefresher? refreshAccessToken,
    HttpClientAdapter? httpClientAdapter,
  }) {
    final dio = Dio(
      BaseOptions(
        baseUrl: baseUrl,
        connectTimeout: timeout,
        sendTimeout: timeout,
        receiveTimeout: timeout,
        contentType: Headers.jsonContentType,
        responseType: ResponseType.json,
      ),
    );
    // Tests replace the transport; the app uses Dio's default.
    if (httpClientAdapter != null) dio.httpClientAdapter = httpClientAdapter;
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          // A retry after refresh already carries the new token.
          if (options.extra[_retriedKey] == true) return handler.next(options);
          final token = await tokenProvider();
          if (token != null && token.isNotEmpty) {
            options.headers['Authorization'] = 'Bearer $token';
          }
          handler.next(options);
        },
        // ADR-0012: on 401 try one refresh and repeat the request once; if
        // that fails the 401 surfaces as SyncAuthException (authRequired).
        onError: (error, handler) async {
          final options = error.requestOptions;
          if (refreshAccessToken == null ||
              error.response?.statusCode != 401 ||
              options.extra[_retriedKey] == true) {
            return handler.next(error);
          }
          final token = await refreshAccessToken();
          if (token == null || token.isEmpty) return handler.next(error);
          options.extra[_retriedKey] = true;
          options.headers['Authorization'] = 'Bearer $token';
          try {
            handler.resolve(await dio.fetch<dynamic>(options));
          } on DioException catch (retryError) {
            handler.next(retryError);
          }
        },
      ),
    );
    return HttpSyncApi(dio, pushPath: pushPath, pullPath: pullPath);
  }

  static const _retriedKey = 'om_auth_retried';

  final Dio _dio;
  final String pushPath;
  final String pullPath;

  @override
  Future<PushResponse> push(List<PushOperation> operations) async {
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        pushPath,
        data: {
          'operations': [for (final op in operations) op.toJson()],
        },
      );
      return PushResponse.fromJson(response.data ?? const {});
    } on DioException catch (e) {
      throw mapDioException(e);
    }
  }

  @override
  Future<PullPage> pull(
    String entityType, {
    String? cursor,
    int limit = 100,
  }) async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        pullPath,
        queryParameters: {
          'entityType': entityType,
          'since': ?cursor,
          'limit': limit,
        },
      );
      return PullPage.fromJson(response.data ?? const {});
    } on DioException catch (e) {
      throw mapDioException(e);
    }
  }

  /// Maps transport errors to the sync error classes.
  static SyncApiException mapDioException(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
      case DioExceptionType.connectionError:
      case DioExceptionType.cancel:
      case DioExceptionType.unknown:
        return SyncNetworkException(e.message ?? e.type.name);
      case DioExceptionType.badCertificate:
        return SyncNetworkException('Bad certificate: ${e.message}');
      case DioExceptionType.badResponse:
        final status = e.response?.statusCode ?? 0;
        final data = e.response?.data;
        final error = data is Map && data['error'] is Map
            ? OperationError.fromJson(
                (data['error'] as Map).cast<String, dynamic>(),
              )
            : null;
        final message = error?.toString() ?? 'HTTP $status';
        if (status == 401 || status == 403) {
          return SyncAuthException(message, statusCode: status);
        }
        if (status == 429 || status >= 500) {
          final retryAfter = int.tryParse(
            e.response?.headers.value('retry-after') ?? '',
          );
          return SyncServerException(
            message,
            statusCode: status,
            retryAfter: retryAfter == null
                ? null
                : Duration(seconds: retryAfter),
          );
        }
        return SyncBadRequestException(
          message,
          statusCode: status,
          error: error,
        );
    }
  }
}
