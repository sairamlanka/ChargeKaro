import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app.dart';
import 'push.dart';
import 'ring_alert.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  AppLogging.start(AppConfig.fromEnvironment(), app: 'ChargeKaro Business');
  // The Business logo shows for 3 seconds while the app starts up behind it.
  runApp(const SplashGate(load: _start, logo: businessLogoAsset));
}

Future<Widget> _start() async {
  final config = AppConfig.fromEnvironment();
  if (!config.isUsable) {
    Logger('App').severe('Not configured: ${config.problems.join(' ')}');
    return MaterialApp(theme: AppTheme.light(), home: SetupRequiredScreen(appName: 'ChargeKaro Business', problems: config.problems));
  }
  await initializeSupabase(config);
  await RingAlert.initialize();
  await Push.initialize();
  // Remembers the open screen, so the app reopens on it if Android closes
  // it in the background. Without storage the app just opens on Home.
  RouteMemory? memory;
  try {
    final prefs = await SharedPreferences.getInstance();
    memory = RouteMemory(
      read: () => prefs.getString(lastRouteKey),
      write: (v) async {
        v == null ? await prefs.remove(lastRouteKey) : await prefs.setString(lastRouteKey, v);
      },
    )..watchLifecycle();
  } catch (_) {}
  return ProviderScope(
    overrides: [
      appConfigProvider.overrideWithValue(config),
      clientAppProvider.overrideWithValue('business'),
      supabaseClientProvider.overrideWithValue(Supabase.instance.client),
      routeMemoryProvider.overrideWithValue(memory),
    ],
    child: const BusinessApp(),
  );
}
