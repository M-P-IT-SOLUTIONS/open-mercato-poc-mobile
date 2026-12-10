import 'dart:io' show Platform;

import 'package:dio/dio.dart';

import '../../app/credentials_store.dart';
import 'pairing_link.dart';

/// Why pairing failed, in words the user can act on.
class PairingException implements Exception {
  PairingException(this.message, {this.code});

  final String message;
  final String? code;

  @override
  String toString() => message;
}

/// Talks to the `mobile_auth` module (POST /api/mobile_auth/pair) and to the
/// Open Mercato refresh endpoint (POST /api/auth/session/refresh).
class PairingClient {
  PairingClient({Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(seconds: 15),
              contentType: Headers.jsonContentType,
              responseType: ResponseType.json,
            ),
          );

  final Dio _dio;

  /// Redeems the code from a scanned QR code and returns the session for the
  /// user who showed it.
  Future<OmSession> pair(PairingLink link, {required String deviceId}) =>
      _redeem(link.serverUrl, {'code': link.code}, deviceId);

  /// Redeems the 6-digit code shown under the QR code. The server address is
  /// not in those digits, so it is given separately.
  Future<OmSession> pairWithShortCode(
    String serverUrl,
    String shortCode, {
    required String deviceId,
  }) => _redeem(serverUrl, {'shortCode': shortCode}, deviceId);

  Future<OmSession> _redeem(
    String serverUrl,
    Map<String, String> code,
    String deviceId,
  ) async {
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '$serverUrl/api/mobile_auth/pair',
        data: {
          ...code,
          'deviceId': deviceId,
          'platform': _platform(),
          'deviceName': _deviceName(),
          'clientAppVersion': '1.0.0',
          'osVersion': _osVersion(),
        },
      );
      final data = response.data ?? const {};
      final token = data['token'];
      final refresh = data['refreshToken'];
      if (token is! String || refresh is! String) {
        throw PairingException('Serwer nie zwrócił sesji.');
      }
      return OmSession(
        serverUrl: serverUrl,
        accessToken: token,
        refreshToken: refresh,
      );
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  /// New access token for a refresh token, or `null` when the session is gone.
  Future<String?> refresh(String serverUrl, String refreshToken) async {
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '$serverUrl/api/auth/session/refresh',
        data: {'refreshToken': refreshToken},
      );
      final token = response.data?['accessToken'];
      return token is String && token.isNotEmpty ? token : null;
    } on DioException {
      return null;
    }
  }

  static PairingException _map(DioException e) {
    final status = e.response?.statusCode;
    final data = e.response?.data;
    final code = data is Map && data['error'] is Map
        ? (data['error'] as Map)['code']?.toString()
        : null;
    if (status == null) {
      return PairingException(
        'Brak połączenia z serwerem. Sprawdź internet i adres serwera.',
      );
    }
    return switch ((status, code)) {
      (400, 'INVALID_PAIRING_CODE') => PairingException(
        'Kod jest nieważny albo wygasł. Wygeneruj nowy w panelu Open Mercato.',
        code: code,
      ),
      (403, _) => PairingException(
        'To konto nie może się zalogować.',
        code: code,
      ),
      (429, _) => PairingException(
        'Za dużo prób. Odczekaj minutę albo zeskanuj kod QR.',
        code: code,
      ),
      (404, _) => PairingException(
        'Pod tym adresem nie ma logowania aplikacji Open Mercato. Sprawdź adres serwera.',
        code: code,
      ),
      _ => PairingException(
        'Logowanie nie powiodło się ($status).',
        code: code,
      ),
    };
  }

  static String _platform() {
    if (Platform.isAndroid) return 'android';
    if (Platform.isIOS) return 'ios';
    return 'web';
  }

  static String _deviceName() {
    final os = Platform.isAndroid
        ? 'Android'
        : Platform.isIOS
        ? 'iOS'
        : Platform.operatingSystem;
    return 'Aplikacja Open Mercato ($os)';
  }

  static String _osVersion() {
    final version = Platform.operatingSystemVersion;
    return version.length > 64 ? version.substring(0, 64) : version;
  }
}
