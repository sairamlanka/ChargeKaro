import 'dart:math';

import 'device_identity.dart';

/// Headers that let the Edge Functions spot replayed requests
/// (x-ck-nonce, used once; x-ck-ts, must be within 5 minutes) and tie a
/// request to this install (x-ck-device). Added to every Edge Function call
/// by [SecureHttpClient].
abstract final class RequestHeaders {
  static final _random = Random.secure();

  static String nonce() => List.generate(24, (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();

  static Future<Map<String, String>> build({DateTime? now}) async => {
        'x-ck-nonce': nonce(),
        'x-ck-ts': (now ?? DateTime.now()).millisecondsSinceEpoch.toString(),
        'x-ck-device': await DeviceIdentity.id(),
      };
}
