import 'dart:math';

import 'package:flutter/foundation.dart';

import 'secure_store.dart';

/// A random id for this app install, kept in secure storage. Sent with
/// sign-ins (new-device alerts) and device reports. Not a hardware id.
abstract final class DeviceIdentity {
  static const _key = 'ck_device_id';
  static String? _cached;

  static Future<String> id() async {
    final cached = _cached;
    if (cached != null) return cached;
    String? v;
    try {
      v = await SecureStore.instance.read(_key);
    } catch (_) {
      v = null;
    }
    if (v == null || v.length < 8) {
      final r = Random.secure();
      v = 'd-${List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
      try {
        await SecureStore.instance.write(_key, v);
      } catch (_) {
        // Keep it for this run at least.
      }
    }
    return _cached = v;
  }

  /// A rough, human label for alert emails ("Android phone", "Web browser").
  static String label() {
    if (kIsWeb) return 'Web browser';
    return switch (defaultTargetPlatform) {
      TargetPlatform.android => 'Android phone',
      TargetPlatform.iOS => 'iPhone',
      TargetPlatform.windows => 'Windows PC',
      TargetPlatform.macOS => 'Mac',
      _ => 'Device',
    };
  }

  /// Tests only.
  static void reset([String? value]) => _cached = value;
}
