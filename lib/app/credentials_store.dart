import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Session with Open Mercato after QR pairing (contract §5.1).
class OmSession {
  const OmSession({
    required this.serverUrl,
    required this.accessToken,
    required this.refreshToken,
  });

  /// Base URL taken from the QR code; all API calls go there.
  final String serverUrl;
  final String accessToken;
  final String refreshToken;
}

/// Open Mercato credentials. Kept in secure storage, never in SQLite.
abstract class CredentialsStore {
  Future<String?> readToken();
  Future<void> writeToken(String? token);

  Future<String?> readServerUrl();
  Future<String?> readRefreshToken();

  /// Stores a whole session (server, access token, refresh token).
  Future<void> writeSession(OmSession session);

  /// Forgets the session (logout / "disconnect this device").
  Future<void> clearSession();

  /// Stable id of this installation, sent as `deviceId` when pairing.
  Future<String> deviceId();
}

class SecureCredentialsStore implements CredentialsStore {
  SecureCredentialsStore({String? initialToken, FlutterSecureStorage? storage})
    : _initialToken = initialToken,
      _storage = storage ?? const FlutterSecureStorage();

  static const _tokenKey = 'om_access_token';
  static const _refreshKey = 'om_refresh_token';
  static const _serverKey = 'om_server_url';
  static const _deviceKey = 'om_device_id';

  final String? _initialToken;
  final FlutterSecureStorage _storage;
  String? _cached;
  bool _loaded = false;

  @override
  Future<String?> readToken() async {
    if (!_loaded) {
      _cached = await _storage.read(key: _tokenKey);
      if ((_cached == null || _cached!.isEmpty) &&
          (_initialToken?.isNotEmpty ?? false)) {
        _cached = _initialToken;
      }
      _loaded = true;
    }
    return _cached;
  }

  @override
  Future<void> writeToken(String? token) async {
    _cached = token;
    _loaded = true;
    if (token == null || token.isEmpty) {
      await _storage.delete(key: _tokenKey);
    } else {
      await _storage.write(key: _tokenKey, value: token);
    }
  }

  @override
  Future<String?> readServerUrl() => _storage.read(key: _serverKey);

  @override
  Future<String?> readRefreshToken() => _storage.read(key: _refreshKey);

  @override
  Future<void> writeSession(OmSession session) async {
    await _storage.write(key: _serverKey, value: session.serverUrl);
    await _storage.write(key: _refreshKey, value: session.refreshToken);
    await writeToken(session.accessToken);
  }

  @override
  Future<void> clearSession() async {
    await _storage.delete(key: _serverKey);
    await _storage.delete(key: _refreshKey);
    _cached = null;
    _loaded = true;
    await _storage.delete(key: _tokenKey);
  }

  @override
  Future<String> deviceId() async {
    final existing = await _storage.read(key: _deviceKey);
    if (existing != null && existing.isNotEmpty) return existing;
    final id = randomUuidV4();
    await _storage.write(key: _deviceKey, value: id);
    return id;
  }
}

class InMemoryCredentialsStore implements CredentialsStore {
  InMemoryCredentialsStore([this._token]);

  String? _token;
  String? _serverUrl;
  String? _refreshToken;
  final String _deviceId = randomUuidV4();

  @override
  Future<String?> readToken() async => _token;

  @override
  Future<void> writeToken(String? token) async => _token = token;

  @override
  Future<String?> readServerUrl() async => _serverUrl;

  @override
  Future<String?> readRefreshToken() async => _refreshToken;

  @override
  Future<void> writeSession(OmSession session) async {
    _serverUrl = session.serverUrl;
    _refreshToken = session.refreshToken;
    _token = session.accessToken;
  }

  @override
  Future<void> clearSession() async {
    _serverUrl = null;
    _refreshToken = null;
    _token = null;
  }

  @override
  Future<String> deviceId() async => _deviceId;
}

/// Random RFC 4122 version 4 UUID.
String randomUuidV4() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
      '${hex.substring(16, 20)}-${hex.substring(20)}';
}
