import 'dart:async';
import 'dart:convert';

import 'package:shared_models/shared_models.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../failure.dart';
import '../security/device_identity.dart';
import 'base.dart';

/// Supabase Auth plus the signed-in user's access. Roles always come from
/// the database (my_platform_access / my_business_access), never from the
/// client or user metadata.
class AuthRepository extends Repository {
  AuthRepository(super.client, {this.redirectUrl, this.app});

  final String? redirectUrl;

  /// Which app this is ('business' or 'admin'; see [clientAppProvider]).
  /// When set, every sign-in is checked against the account's kind
  /// (my_app_access): an account of another app is signed out at once and
  /// gets the same error as a wrong password, so nothing about it is shown.
  final String? app;

  static const wrongApp = AppFailure(FailureKind.unauthenticated, 'invalid_credentials', 'Email or password is incorrect.');

  /// True when this account may use [app] (always true when no app is set).
  Future<bool> hasAppAccess() async {
    if (app == null) return true;
    return await rpc<bool?>('my_app_access', {'p_app': app}) == true;
  }

  /// After a sign-in: keeps the session only for an account of this app.
  Future<void> _enforceApp() async {
    if (app == null || client.auth.currentSession == null) return;
    bool ok;
    try {
      ok = await hasAppAccess();
    } catch (_) {
      // Can't tell (offline): don't keep a session we couldn't check.
      ok = false;
    }
    if (!ok) {
      await client.auth.signOut();
      throw wrongApp;
    }
  }

  Stream<AuthState> get changes => client.auth.onAuthStateChange;
  User? get currentUser => client.auth.currentUser;

  /// Admin and business apps sign in through the secure-login Edge Function
  /// (5-try lockout, failed-login and new-device alerts). Until that
  /// function is deployed (404) the app falls back to Supabase Auth directly.
  Future<void> signIn(String email, String password, {String? deviceName}) => guard(() async {
        final normalized = email.trim().toLowerCase();
        if (app == 'admin' || app == 'business') {
          final viaFunction = await _secureSignIn(normalized, password, deviceName: deviceName);
          if (!viaFunction) await client.auth.signInWithPassword(email: normalized, password: password);
        } else {
          await client.auth.signInWithPassword(email: normalized, password: password);
        }
        await _enforceApp();
      });

  /// True when the secure-login function answered (session restored).
  Future<bool> _secureSignIn(String email, String password, {String? deviceName}) async {
    try {
      final res = await client.functions.invoke('secure-login', body: {
        'email': email,
        'password': password,
        'app': app,
        'device_id': await DeviceIdentity.id(),
        'device_name': deviceName ?? DeviceIdentity.label(),
      }).timeout(const Duration(seconds: 25));
      final data = res.data;
      if (data is! Map || data['refresh_token'] is! String) {
        throw const AppFailure(FailureKind.server, 'sign_in_unavailable', 'Sign-in is not available right now. Please try again.');
      }
      await client.auth.recoverSession(jsonEncode(data));
      return true;
    } on FunctionException catch (e) {
      if (e.status == 404) return false;
      final details = e.details;
      final code = details is Map ? details['error']?.toString() ?? 'sign_in_failed' : 'sign_in_failed';
      final message = details is Map ? details['message']?.toString() : null;
      throw AppFailure(
        switch (e.status) {
          400 || 401 => FailureKind.unauthenticated,
          403 => FailureKind.forbidden,
          422 => FailureKind.validation,
          429 => FailureKind.conflict,
          _ => FailureKind.server,
        },
        code == 'invalid_credentials' ? 'invalid_credentials' : code,
        code == 'invalid_credentials' ? 'Email or password is incorrect.' : (message ?? 'Sign-in failed. Please try again.'),
      );
    } on TimeoutException {
      throw const AppFailure(FailureKind.network, 'timeout', 'This is taking too long. Check your connection and try again.');
    }
  }

  // ---------------------------------------------------------------------------
  // Two-factor sign-in (TOTP authenticator app)
  // ---------------------------------------------------------------------------

  Future<SecurityRequirements> securityRequirements() async =>
      SecurityRequirements.fromJson(await rpc<Object?>('my_security_requirements'));

  /// Current and next assurance level of this session (aal1 / aal2).
  AuthMFAGetAuthenticatorAssuranceLevelResponse assurance() => client.auth.mfa.getAuthenticatorAssuranceLevel();

  Future<List<Factor>> verifiedTotpFactors() => guard(() async => (await client.auth.mfa.listFactors()).totp);

  /// Starts enrolment: returns the factor id, the secret and an otpauth:// URI for a QR code.
  /// Unverified leftovers from an earlier try are removed first.
  Future<({String factorId, String secret, String uri})> enrollTotp({String? friendlyName}) => guard(() async {
        final all = await client.auth.mfa.listFactors();
        for (final f in all.all.where((f) => f.factorType == FactorType.totp && f.status == FactorStatus.unverified)) {
          await client.auth.mfa.unenroll(f.id);
        }
        final res = await client.auth.mfa.enroll(
          factorType: FactorType.totp,
          issuer: 'ChargeKaro',
          friendlyName: friendlyName ?? 'ChargeKaro ${app ?? ''} ${DateTime.now().millisecondsSinceEpoch}'.trim(),
        );
        return (factorId: res.id, secret: res.totp?.secret ?? '', uri: res.totp?.uri ?? '');
      });

  /// Verifies a 6-digit code; on success the session becomes aal2.
  Future<void> verifyTotp(String factorId, String code) => guard(() async {
        await client.auth.mfa.challengeAndVerify(factorId: factorId, code: code.trim());
      });

  /// Returns true when the account needs email confirmation before sign-in.
  Future<bool> signUp({required String email, required String password, required String fullName, String? phone}) =>
      guard(() async {
        final res = await client.auth.signUp(
          email: email.trim().toLowerCase(),
          password: password,
          emailRedirectTo: redirectUrl,
          data: {'full_name': fullName.trim(), 'phone': ?phone},
        );
        return res.session == null;
      });

  Future<void> sendEmailOtp(String email) =>
      guard(() => client.auth.signInWithOtp(email: email.trim().toLowerCase(), shouldCreateUser: false, emailRedirectTo: redirectUrl));

  Future<void> verifyEmailOtp(String email, String token, {OtpType type = OtpType.email}) => guard(() async {
        await client.auth.verifyOTP(email: email.trim().toLowerCase(), token: token.trim(), type: type);
        await _enforceApp();
      });

  Future<void> resendConfirmation(String email) =>
      guard(() => client.auth.resend(type: OtpType.signup, email: email.trim().toLowerCase(), emailRedirectTo: redirectUrl));

  /// [redirectTo] overrides the app's redirect, e.g. the admin website's own address.
  Future<void> sendPasswordReset(String email, {String? redirectTo}) =>
      guard(() => client.auth.resetPasswordForEmail(email.trim().toLowerCase(), redirectTo: redirectTo ?? redirectUrl));

  /// Also clears the "change your temporary password" flag set on logins the
  /// business owner created (team-members Edge Function).
  Future<void> updatePassword(String password) =>
      guard(() => client.auth.updateUser(UserAttributes(password: password, data: {'must_change_password': false})));

  Future<void> signOut() => guard(() => client.auth.signOut());

  Future<PlatformAccess> platformAccess() async => PlatformAccess.fromJson(await rpc<Object?>('my_platform_access'));

  Future<List<BusinessAccess>> businessAccess() async {
    final list = await rpc<List<dynamic>?>('my_business_access');
    return (list ?? const []).map(BusinessAccess.fromJson).toList();
  }

  Future<Map<String, dynamic>?> myProfile() =>
      guard(() => client.from('profiles').select('id, full_name, phone, email, locale').eq('id', uid).maybeSingle());

  Future<void> updateProfile({required String fullName}) =>
      guard(() async => client.from('profiles').update({'full_name': fullName.trim()}).eq('id', uid));

  /// Maps an auth failure into one the UI can show; exposed for tests.
  static AppFailure describe(Object error) => AppFailure.from(error);
}
