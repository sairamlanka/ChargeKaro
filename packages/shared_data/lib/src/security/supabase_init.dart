import 'package:supabase_flutter/supabase_flutter.dart';

import '../config.dart';
import 'secure_http.dart';
import 'secure_session_storage.dart';

/// Supabase.initialize for every ChargeKaro app, with the hardening on:
/// session and PKCE verifier in encrypted storage, replay headers on Edge
/// Function calls, and certificate pinning when built with CERT_PINNING=true.
Future<Supabase> initializeSupabase(AppConfig config) => Supabase.initialize(
      url: config.supabaseUrl,
      publishableKey: config.supabaseKey,
      debug: false, // Supabase's own logs go through AppLogging instead
      httpClient: SecureHttpClient.fromEnvironment(),
      authOptions: FlutterAuthClientOptions(
        authFlowType: AuthFlowType.pkce,
        localStorage: SecureSessionStorage.forUrl(config.supabaseUrl),
        pkceAsyncStorage: const SecurePkceStorage(),
      ),
    );
