import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// The phone's back button for the whole app.
///
/// The router pops the open screen, sheet or dialog first. When there is
/// nothing left to pop (a tab's first screen, or a screen opened on its own
/// from a link or after payment), back goes to the screen [parentOf] names
/// instead of closing the app. On the home screen ([parentOf] returns null)
/// the first press shows "Press back again to exit" and only a second press
/// within [window] closes the app.
class AppBackButtonDispatcher extends RootBackButtonDispatcher {
  AppBackButtonDispatcher({
    required this.location,
    required this.parentOf,
    required this.goTo,
    required this.messengerKey,
    this.exitMessage = _defaultExitMessage,
    this.onExit,
    this.window = const Duration(seconds: 2),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// The location now on screen, e.g. `/booking/123`.
  final String Function() location;

  /// Where back goes from [location] when the router has nothing to pop;
  /// null on the home screen.
  final String? Function(String location) parentOf;

  /// Opens a location (usually `router.go`).
  final void Function(String location) goTo;

  /// Shows the "press back again" message.
  final GlobalKey<ScaffoldMessengerState> messengerKey;
  final String Function() exitMessage;

  /// Called just before the app closes from the back button.
  final VoidCallback? onExit;
  final Duration window;
  final DateTime Function() _clock;
  DateTime? _lastPress;

  static String _defaultExitMessage() => 'Press back again to exit';

  @override
  Future<bool> invokeCallback(Future<bool> defaultValue) async {
    final popped = await super.invokeCallback(defaultValue);
    if (popped) {
      _lastPress = null;
      return true;
    }
    return handleNothingToPop();
  }

  /// What back does when the router had nothing to pop. True keeps the app
  /// open, false lets it close.
  @visibleForTesting
  bool handleNothingToPop() {
    final here = location();
    final parent = parentOf(here);
    if (parent != null && parent != here) {
      _lastPress = null;
      goTo(parent);
      return true;
    }
    final now = _clock();
    final last = _lastPress;
    if (last != null && now.difference(last) <= window) {
      _lastPress = null;
      onExit?.call();
      return false;
    }
    _lastPress = now;
    final messenger = messengerKey.currentState;
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        key: const ValueKey('press-back-again'),
        content: Text(exitMessage()),
        duration: window,
        behavior: SnackBarBehavior.floating,
      ));
    return true;
  }
}

/// For `MaterialApp.router(onNavigationNotification:)`. On Android the app
/// always takes the back button itself, so [AppBackButtonDispatcher] decides
/// what it does. Without this, newer Android versions close the app straight
/// away whenever the open screen has nothing to pop (for example on the
/// Bookings tab), and the app never hears about the press.
bool appHandlesBack(NavigationNotification notification) {
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    SystemNavigator.setFrameworkHandlesBack(true);
  } else {
    SystemNavigator.setFrameworkHandlesBack(notification.canHandlePop);
  }
  return true;
}

/// Remembers the screen the user is on, so that when Android closes the app
/// in the background (to free memory while another app is open) it opens
/// again on that screen instead of on the home screen.
///
/// Stored as `<millis since epoch>|<location>`. A location older than
/// [maxAge] since the app was last left is ignored, so coming back the next
/// day starts fresh on the home screen.
class RouteMemory {
  RouteMemory({required this.read, required this.write, this.maxAge = const Duration(hours: 1), DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  final String? Function() read;
  final Future<void> Function(String? value) write;
  final Duration maxAge;
  final DateTime Function() _clock;
  String? _current;
  AppLifecycleListener? _life;

  /// The location to reopen, or null to start on the home screen.
  String? restore() {
    final raw = read();
    if (raw == null) return null;
    final bar = raw.indexOf('|');
    if (bar <= 0) return null;
    final at = int.tryParse(raw.substring(0, bar));
    final location = raw.substring(bar + 1);
    if (at == null || !location.startsWith('/')) return null;
    final age = _clock().difference(DateTime.fromMillisecondsSinceEpoch(at));
    if (age.isNegative || age > maxAge) return null;
    return location;
  }

  /// Saves [location] (null: nothing to reopen).
  void remember(String? location) {
    if (location == _current) return;
    _current = location;
    _save();
  }

  /// Forgets the saved screen, e.g. when the user closes the app with back.
  void clear() {
    _current = null;
    unawaited(write(null));
  }

  /// Re-saves with a fresh time whenever the app goes to the background, so
  /// [maxAge] counts from when the user left, not from when they opened the
  /// screen.
  void watchLifecycle() {
    _life ??= AppLifecycleListener(onHide: _save, onPause: _save);
  }

  void dispose() {
    _life?.dispose();
    _life = null;
  }

  void _save() {
    final l = _current;
    unawaited(write(l == null ? null : '${_clock().millisecondsSinceEpoch}|$l'));
  }
}
