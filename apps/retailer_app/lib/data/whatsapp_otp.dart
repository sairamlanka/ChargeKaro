/// Phone codes sent by ChargeKaro's own phone-otp Edge Function: WhatsApp
/// first, SMS (MSG91) as fallback. On when the build sets
/// OTP_PROVIDER=whatsapp (env/development.json); it then takes over sign-in
/// from Firebase and Supabase phone OTP, which stay behind their own flags.
abstract final class OtpProviderConfig {
  static const provider = String.fromEnvironment('OTP_PROVIDER');
  static bool get whatsapp => provider.toLowerCase() == 'whatsapp';
}

/// Which channels can send sign-in codes in this build: OTP_CHANNELS, a
/// comma list of whatsapp, sms, email (env/development.json). Unset: WhatsApp
/// and SMS (the phone sign-in). With only "email", customers sign in with an
/// email code (email-otp) until the Meta / MSG91 accounts exist; the server
/// switches are WHATSAPP_ENABLED and SMS_ENABLED.
class OtpChannels {
  const OtpChannels(this.channels);

  factory OtpChannels.parse(String raw) {
    final set = raw.split(',').map((s) => s.trim().toLowerCase()).where((s) => s.isNotEmpty).toSet();
    return OtpChannels(set.isEmpty ? const {'whatsapp', 'sms'} : set);
  }

  static final fromBuild = OtpChannels.parse(const String.fromEnvironment('OTP_CHANNELS'));

  final Set<String> channels;

  bool get whatsapp => channels.contains('whatsapp');
  bool get sms => channels.contains('sms');

  /// No phone channel: sign-in is by email code.
  bool get emailSignIn => !whatsapp && !sms;
}

enum OtpChannel { whatsapp, sms }

/// How a code went out, and when the customer may ask for it by SMS instead.
class OtpSent {
  const OtpSent(this.channel, {this.smsFallbackAfter});
  final OtpChannel channel;

  /// Set when the code went by WhatsApp and SMS is available.
  final Duration? smsFallbackAfter;

  static const sms = OtpSent(OtpChannel.sms);

  factory OtpSent.fromJson(Map<String, dynamic> j) {
    final after = j['sms_fallback_after'];
    return OtpSent(
      j['channel'] == 'whatsapp' ? OtpChannel.whatsapp : OtpChannel.sms,
      smsFallbackAfter: after is num ? Duration(seconds: after.toInt()) : null,
    );
  }
}
