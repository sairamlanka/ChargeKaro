import 'package:supabase_flutter/supabase_flutter.dart';

import 'secure_store.dart';

/// Keeps the Supabase session in [SecureStore] instead of SharedPreferences.
/// On first start after the update, a session saved by the old storage is
/// moved over so nobody is signed out.
class SecureSessionStorage extends LocalStorage {
  SecureSessionStorage({required this.persistSessionKey});

  /// The same key supabase_flutter uses by default for [supabaseUrl].
  factory SecureSessionStorage.forUrl(String supabaseUrl) =>
      SecureSessionStorage(persistSessionKey: 'sb-${Uri.parse(supabaseUrl).host.split('.').first}-auth-token');

  final String persistSessionKey;

  late final SharedPreferencesLocalStorage _old = SharedPreferencesLocalStorage(persistSessionKey: persistSessionKey);

  @override
  Future<void> initialize() async {
    try {
      await _old.initialize();
      if (await SecureStore.instance.read(persistSessionKey) == null && await _old.hasAccessToken()) {
        final s = await _old.accessToken();
        if (s != null) await SecureStore.instance.write(persistSessionKey, s);
      }
      await _old.removePersistedSession();
    } catch (_) {
      // Nothing to migrate (or no SharedPreferences on this platform).
    }
  }

  @override
  Future<bool> hasAccessToken() async => (await SecureStore.instance.read(persistSessionKey)) != null;

  @override
  Future<String?> accessToken() => SecureStore.instance.read(persistSessionKey);

  @override
  Future<void> removePersistedSession() => SecureStore.instance.delete(persistSessionKey);

  @override
  Future<void> persistSession(String persistSessionString) => SecureStore.instance.write(persistSessionKey, persistSessionString);
}

/// PKCE code verifier storage in [SecureStore].
class SecurePkceStorage extends GotrueAsyncStorage {
  const SecurePkceStorage();

  @override
  Future<String?> getItem({required String key}) => SecureStore.instance.read(key);

  @override
  Future<void> removeItem({required String key}) => SecureStore.instance.delete(key);

  @override
  Future<void> setItem({required String key, required String value}) => SecureStore.instance.write(key, value);
}
