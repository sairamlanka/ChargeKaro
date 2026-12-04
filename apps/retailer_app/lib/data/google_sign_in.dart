import 'package:flutter/foundation.dart';

/// "Continue with Google" on the sign-in screens. On when the build sets
/// GOOGLE_SIGN_IN=true (env/development.json), which needs the Google
/// provider turned on in Supabase (docs/google-sign-in.md).
///
/// Sign-in goes through Supabase Auth's Google provider in the browser
/// (a Chrome tab on Android), which comes back to the app at
/// [redirectUrl]. That address must be in Supabase's Redirect URLs.
abstract final class GoogleSignInConfig {
  static const enabled = bool.fromEnvironment('GOOGLE_SIGN_IN');

  /// Deep link the browser returns to (AndroidManifest intent-filter).
  static const appRedirect = 'in.chargekaro.app://login-callback';

  /// On the web the page itself is the return address (Supabase Site URL).
  static String? get redirectUrl => kIsWeb ? null : appRedirect;
}
