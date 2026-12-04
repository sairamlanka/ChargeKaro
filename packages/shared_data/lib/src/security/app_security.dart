import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'device_identity.dart';
import 'request_headers.dart';

/// Result of the on-device root / emulator check.
@immutable
class DeviceCheck {
  const DeviceCheck({required this.rooted, this.signals = const [], this.emulator = false});
  final bool rooted;
  final List<String> signals;
  final bool emulator;

  static const unknown = DeviceCheck(rooted: false);
}

/// Android-side protections, through the `in.chargekaro/security` channel
/// (SecurityChannel.kt in each app):
///  * FLAG_SECURE (no screenshots / screen recording / recent-apps preview)
///    while an OTP or payment screen is open;
///  * a root / emulator check;
///  * a Play Integrity token.
/// Elsewhere (web, iOS, tests) every call is a harmless no-op.
abstract final class AppSecurity {
  static const _channel = MethodChannel('in.chargekaro/security');
  static final _log = Logger('AppSecurity');
  static int _secureHolders = 0;

  static bool get _android => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Turns screenshot blocking on until the matching [releaseSecureScreen].
  static Future<void> acquireSecureScreen() async {
    _secureHolders++;
    if (_secureHolders == 1) await _set(true);
  }

  static Future<void> releaseSecureScreen() async {
    if (_secureHolders == 0) return;
    _secureHolders--;
    if (_secureHolders == 0) await _set(false);
  }

  static Future<void> _set(bool on) async {
    if (!_android) return;
    try {
      await _channel.invokeMethod<void>('setSecure', {'on': on});
    } catch (e) {
      _log.fine('setSecure unavailable: $e');
    }
  }

  static Future<DeviceCheck> checkDevice() async {
    if (!_android) return DeviceCheck.unknown;
    try {
      final r = await _channel.invokeMapMethod<String, Object?>('checkDevice');
      return DeviceCheck(
        rooted: r?['rooted'] == true,
        signals: (r?['signals'] as List?)?.whereType<String>().toList() ?? const [],
        emulator: r?['emulator'] == true,
      );
    } catch (e) {
      _log.fine('checkDevice unavailable: $e');
      return DeviceCheck.unknown;
    }
  }

  /// A Play Integrity token, or null (not Android, no Play services, not
  /// configured with PLAY_INTEGRITY_PROJECT_NUMBER, or an error).
  static Future<String?> integrityToken(String nonce) async {
    const project = int.fromEnvironment('PLAY_INTEGRITY_PROJECT_NUMBER');
    if (!_android || project == 0) return null;
    try {
      return await _channel.invokeMethod<String>('integrityToken', {'nonce': nonce, 'project': project});
    } catch (e) {
      _log.fine('integrityToken unavailable: $e');
      return null;
    }
  }

  static bool _reported = false;

  /// Once per app start, after sign-in: sends the root check and a Play
  /// Integrity token to the app-integrity Edge Function. LOG ONLY: the
  /// result never blocks the app. Never throws.
  static Future<void> reportDevice(SupabaseClient client, {required String app}) async {
    if (_reported || client.auth.currentSession == null || !_android) return;
    _reported = true;
    try {
      final check = await checkDevice();
      final nonce = RequestHeaders.nonce();
      final token = await integrityToken(nonce);
      await client.functions.invoke('app-integrity', body: {
        'app': app,
        'device_id': await DeviceIdentity.id(),
        'rooted': check.rooted,
        'root_signals': check.signals,
        'emulator': check.emulator,
        'integrity_token': ?token,
        if (token != null) 'integrity_nonce': nonce,
      });
    } catch (e) {
      _log.fine('device report failed: $e');
    }
  }
}
