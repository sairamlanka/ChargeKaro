import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  AppLogging.start(AppConfig.fromEnvironment(), app: 'ChargeKaro Admin');
  // The Admin logo shows for 3 seconds while the app starts up behind it.
  runApp(const SplashGate(load: _start, logo: adminLogoAsset));
}

Future<Widget> _start() async {
  final config = AppConfig.fromEnvironment();
  if (!config.isUsable) {
    Logger('App').severe('Not configured: ${config.problems.join(' ')}');
    return MaterialApp(theme: AppTheme.light(), home: SetupRequiredScreen(appName: 'ChargeKaro Admin', problems: config.problems));
  }
  await initializeSupabase(config);
  return ProviderScope(
    overrides: [
      appConfigProvider.overrideWithValue(config),
      clientAppProvider.overrideWithValue('admin'),
      supabaseClientProvider.overrideWithValue(Supabase.instance.client),
    ],
    child: const AdminApp(),
  );
}
