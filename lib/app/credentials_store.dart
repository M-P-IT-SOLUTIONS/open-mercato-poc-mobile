import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Access token for Open Mercato. Kept in secure storage, never in SQLite.
abstract class CredentialsStore {
  Future<String?> readToken();
  Future<void> writeToken(String? token);
}

class SecureCredentialsStore implements CredentialsStore {
  SecureCredentialsStore({String? initialToken, FlutterSecureStorage? storage})
    : _initialToken = initialToken,
      _storage = storage ?? const FlutterSecureStorage();

  static const _key = 'om_access_token';

  final String? _initialToken;
  final FlutterSecureStorage _storage;
  String? _cached;
  bool _loaded = false;

  @override
  Future<String?> readToken() async {
    if (!_loaded) {
      _cached = await _storage.read(key: _key);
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
      await _storage.delete(key: _key);
    } else {
      await _storage.write(key: _key, value: token);
    }
  }
}

class InMemoryCredentialsStore implements CredentialsStore {
  InMemoryCredentialsStore([this._token]);

  String? _token;

  @override
  Future<String?> readToken() async => _token;

  @override
  Future<void> writeToken(String? token) async => _token = token;
}
