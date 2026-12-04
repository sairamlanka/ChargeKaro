import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// Alarm for new roadside requests: a full-screen notification that plays
/// ChargeKaro's own alarm sound (res/raw/chargekaro_alert.wav, so it is never
/// mistaken for a phone call) and vibrates until the garage answers, the
/// offer is taken by someone else or its time runs out.
///
/// Works from three places:
/// - the in-app offer pop-up (app open or recently in the background),
/// - the FCM background handler when the app is closed (see push.dart),
/// - a tap on the notification, which opens Requests.
abstract final class RingAlert {
  static final _plugin = FlutterLocalNotificationsPlugin();
  static bool _ready = false;
  static Future<void>? _init;

  /// Route to open after the user tapped a ringing or update notification.
  static final tapped = ValueNotifier<String?>(null);

  // Channel settings are fixed once Android creates the channel, so a new
  // sound or importance needs a new channel id.
  static const _ringChannel = 'garage_requests_alarm';
  static const _oldRingChannel = 'garage_requests_ring'; // used the phone ringtone
  static const _updatesChannel = 'garage_requests_updates';

  static bool get _supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Future<void> initialize() => _init ??= _initialize();

  static Future<void> _initialize() async {
    if (!_supported) return;
    try {
      await _plugin.initialize(
        settings: const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
        onDidReceiveNotificationResponse: (r) => tapped.value = r.payload ?? '/requests',
      );
      try {
        await _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.deleteNotificationChannel(channelId: _oldRingChannel);
      } catch (_) {}
      final launch = await _plugin.getNotificationAppLaunchDetails();
      if (launch?.didNotificationLaunchApp ?? false) tapped.value = launch!.notificationResponse?.payload ?? '/requests';
      _ready = true;
    } catch (e) {
      debugPrint('Ring alert unavailable: $e');
    }
  }

  /// Asks for notification and full-screen permission (Android 13+ / 14+).
  /// Called once when a garage business opens the app.
  static Future<void> ensurePermissions() async {
    await initialize();
    if (!_ready) return;
    final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    try {
      await android?.requestNotificationsPermission();
      await android?.requestFullScreenIntentPermission();
    } catch (e) {
      debugPrint('Ring alert permission: $e');
    }
  }

  /// Stable notification id per request, the same in every isolate.
  static int idFor(String requestId) {
    var h = 0x811c9dc5;
    for (final c in requestId.codeUnits) {
      h = ((h ^ c) * 0x01000193) & 0x7fffffff;
    }
    return h;
  }

  /// Starts ringing for [requestId] until [expiresAt] (at most 5 minutes).
  static Future<void> ring({required String requestId, required String title, required String body, DateTime? expiresAt}) async {
    await initialize();
    if (!_ready) return;
    var timeout = expiresAt == null ? 60000 : expiresAt.difference(DateTime.now()).inMilliseconds;
    if (timeout <= 0) return;
    if (timeout > 300000) timeout = 300000;
    final details = AndroidNotificationDetails(
      _ringChannel,
      'Roadside requests (alarm)',
      channelDescription: 'ChargeKaro alarm when a customer near your garage needs help',
      importance: Importance.max,
      priority: Priority.max,
      category: AndroidNotificationCategory.alarm,
      fullScreenIntent: true,
      visibility: NotificationVisibility.public,
      sound: const RawResourceAndroidNotificationSound('chargekaro_alert'),
      audioAttributesUsage: AudioAttributesUsage.alarm,
      enableVibration: true,
      vibrationPattern: Int64List.fromList([0, 1000, 800, 1000, 800, 1000]),
      ongoing: true,
      autoCancel: true,
      timeoutAfter: timeout,
      ticker: title,
      // FLAG_INSISTENT: the sound and vibration repeat until cancelled.
      additionalFlags: Int32List.fromList([4]),
    );
    try {
      await _plugin.show(
        id: idFor(requestId),
        title: title,
        body: body,
        notificationDetails: NotificationDetails(android: details),
        payload: '/requests',
      );
    } catch (e) {
      debugPrint('Ring alert failed: $e');
    }
  }

  /// Stops the ring for [requestId] (answered, taken, expired or dismissed).
  static Future<void> stop(String requestId) async {
    await initialize();
    if (!_ready) return;
    try {
      await _plugin.cancel(id: idFor(requestId));
    } catch (_) {}
  }

  /// A quiet notification, e.g. "taken by another garage".
  static Future<void> note({required String requestId, required String title, required String body}) async {
    await initialize();
    if (!_ready) return;
    const details = AndroidNotificationDetails(
      _updatesChannel,
      'Roadside request updates',
      channelDescription: 'When a request you were offered is taken or withdrawn',
      importance: Importance.defaultImportance,
    );
    try {
      await _plugin.show(id: idFor(requestId) ^ 1, title: title, body: body, notificationDetails: const NotificationDetails(android: details), payload: '/requests');
    } catch (_) {}
  }

  /// Handles a data-only push (app open, in the background or closed).
  static Future<void> handlePush(Map<String, dynamic> data) async {
    final requestId = data['request_id']?.toString();
    if (requestId == null || requestId.isEmpty) return;
    final title = data['title']?.toString() ?? 'New roadside request';
    final body = data['body']?.toString() ?? '';
    switch (data['type']) {
      case 'assistance.new_offer':
        await ring(requestId: requestId, title: title, body: body, expiresAt: DateTime.tryParse(data['expires_at']?.toString() ?? ''));
      case 'assistance.offer_withdrawn':
        await stop(requestId);
        await note(requestId: requestId, title: title, body: body);
    }
  }
}
