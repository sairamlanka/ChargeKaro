import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Encrypted key-value storage (Android Keystore / iOS Keychain; WebCrypto
/// on the web). Holds the Supabase session (refresh token) and the device id
/// instead of plain SharedPreferences.
class SecureStore {
  SecureStore._(this._storage);

  static SecureStore instance = SecureStore._(const FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: true),
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
  ));

  /// Tests: an in-memory store.
  static void useMemory() => instance = _MemoryStore();

  final FlutterSecureStorage? _storage;

  Future<String?> read(String key) => _storage!.read(key: key);
  Future<void> write(String key, String value) => _storage!.write(key: key, value: value);
  Future<void> delete(String key) => _storage!.delete(key: key);
}

class _MemoryStore extends SecureStore {
  _MemoryStore() : super._(null);
  final _m = <String, String>{};
  @override
  Future<String?> read(String key) async => _m[key];
  @override
  Future<void> write(String key, String value) async => _m[key] = value;
  @override
  Future<void> delete(String key) async => _m.remove(key);
}
