import 'package:meta/meta.dart';

import 'json.dart';

/// One row of the Suspicious activity list (security_events).
@immutable
class SecurityEvent {
  const SecurityEvent({
    required this.id,
    required this.kind,
    required this.severity,
    required this.actionTaken,
    required this.occurrences,
    required this.firstSeenAt,
    required this.lastSeenAt,
    this.userId,
    this.userName,
    this.subject,
    this.ip,
    this.deviceId,
    this.app,
    this.details = const {},
    this.reviewedAt,
  });

  factory SecurityEvent.fromJson(Object? json) {
    final j = Json.of(json);
    return SecurityEvent(
      id: j.str('id'),
      kind: j.str('kind'),
      severity: j.strOrNull('severity') ?? 'warning',
      actionTaken: j.strOrNull('action_taken') ?? 'logged',
      occurrences: j.integer('occurrences', 1),
      firstSeenAt: j.dateTime('first_seen_at'),
      lastSeenAt: j.dateTime('last_seen_at'),
      userId: j.strOrNull('user_id'),
      userName: j.strOrNull('user_name'),
      subject: j.strOrNull('subject'),
      ip: j.strOrNull('ip'),
      deviceId: j.strOrNull('device_id'),
      app: j.strOrNull('app'),
      details: j['details'] is Map ? Map<String, dynamic>.from(j['details']! as Map) : const {},
      reviewedAt: j.dateTimeOrNull('reviewed_at'),
    );
  }

  final String id;
  final String kind;
  final String severity;
  final String actionTaken;
  final int occurrences;
  final DateTime firstSeenAt;
  final DateTime lastSeenAt;
  final String? userId;
  final String? userName;
  final String? subject;
  final String? ip;
  final String? deviceId;
  final String? app;
  final Map<String, dynamic> details;
  final DateTime? reviewedAt;

  bool get isCritical => severity == 'critical';
  bool get reviewed => reviewedAt != null;

  /// Plain-English name of [kind].
  String get title => securityKindLabel(kind);
}

/// Plain-English labels for event kinds.
String securityKindLabel(String kind) {
  const labels = {
    'login.failed': 'Failed sign-in',
    'login.lockout': 'Account locked (5 failed sign-ins)',
    'login.credential_stuffing': 'Many failed sign-ins from one IP',
    'login.new_device': 'Sign-in from a new device',
    'otp.bombing': 'OTP bombing (too many codes)',
    'otp.brute_force': 'OTP guessing (too many wrong codes)',
    'otp.captcha_required': 'Captcha asked (many code requests)',
    'otp.many_requests': 'Many code requests from one IP',
    'otp.dev_lookup': 'Test OTP looked up',
    'otp.dev_lookup_denied': 'Test OTP lookup refused',
    'otp.dev_lookup_limited': 'Test OTP lookups rate limited',
    'signup.bombing': 'Many sign-ups from one IP',
    'scraping': 'Scraping (too many searches)',
    'replay.replayed': 'Replayed request',
    'replay.stale': 'Old (stale) request',
    'replay.missing': 'Request without replay protection',
    'payment.invalid_signature': 'Payment with a bad signature',
    'payment.webhook_invalid_signature': 'Fake payment webhook',
    'payment.amount_mismatch': 'Price tampering (amount mismatch)',
    'payment.gateway_mismatch': 'Payment order mismatch',
    'device.rooted': 'Rooted / jailbroken device',
    'device.emulator': 'Emulator',
    'device.integrity_failed': 'Play Integrity check failed',
    'device.integrity_error': 'Play Integrity check error',
  };
  if (labels[kind] != null) return labels[kind]!;
  if (kind.startsWith('rate_limit.')) return 'Rate limit hit (${kind.substring(11).replaceAll('_', ' ')})';
  return kind.replaceAll('_', ' ').replaceAll('.', ': ');
}

@immutable
class SecurityBlock {
  const SecurityBlock({
    required this.id,
    required this.kind,
    required this.value,
    required this.reason,
    required this.automatic,
    required this.active,
    required this.createdAt,
    this.expiresAt,
    this.liftedAt,
    this.createdByName,
  });

  factory SecurityBlock.fromJson(Object? json) {
    final j = Json.of(json);
    return SecurityBlock(
      id: j.str('id'),
      kind: j.str('kind'),
      value: j.str('value'),
      reason: j.strOrNull('reason') ?? '',
      automatic: j.boolean('automatic'),
      active: j.boolean('active'),
      createdAt: j.dateTime('created_at'),
      expiresAt: j.dateTimeOrNull('expires_at'),
      liftedAt: j.dateTimeOrNull('lifted_at'),
      createdByName: j.strOrNull('created_by_name'),
    );
  }

  final String id;
  final String kind;
  final String value;
  final String reason;
  final bool automatic;
  final bool active;
  final DateTime createdAt;
  final DateTime? expiresAt;
  final DateTime? liftedAt;
  final String? createdByName;
}

@immutable
class LoginAttempt {
  const LoginAttempt({required this.id, required this.email, required this.success, required this.createdAt, this.app, this.ip, this.deviceId, this.reason});

  factory LoginAttempt.fromJson(Object? json) {
    final j = Json.of(json);
    return LoginAttempt(
      id: j.integer('id'),
      email: j.str('email'),
      success: j.boolean('success'),
      createdAt: j.dateTime('created_at'),
      app: j.strOrNull('app'),
      ip: j.strOrNull('ip'),
      deviceId: j.strOrNull('device_id'),
      reason: j.strOrNull('reason'),
    );
  }

  final int id;
  final String email;
  final bool success;
  final DateTime createdAt;
  final String? app;
  final String? ip;
  final String? deviceId;
  final String? reason;
}

@immutable
class SecurityOverview {
  const SecurityOverview({
    this.last24h = const {},
    this.criticalOpen = 0,
    this.unreviewed = 0,
    this.activeBlocks = 0,
    this.failedLogins24h = 0,
  });

  factory SecurityOverview.fromJson(Object? json) {
    final j = Json.of(json);
    final m = j['last_24h'];
    return SecurityOverview(
      last24h: m is Map ? {for (final e in m.entries) e.key.toString(): (e.value as num).toInt()} : const {},
      criticalOpen: j.integer('critical_open', 0),
      unreviewed: j.integer('unreviewed', 0),
      activeBlocks: j.integer('active_blocks', 0),
      failedLogins24h: j.integer('failed_logins_24h', 0),
    );
  }

  final Map<String, int> last24h;
  final int criticalOpen;
  final int unreviewed;
  final int activeBlocks;
  final int failedLogins24h;
}

/// my_security_requirements(): whether this account must use two-factor sign-in.
@immutable
class SecurityRequirements {
  const SecurityRequirements({
    this.isPlatformStaff = false,
    this.isBusinessOwner = false,
    this.hasVerifiedFactor = false,
    this.aal = 'aal1',
    this.requiredGlobally = false,
  });

  factory SecurityRequirements.fromJson(Object? json) {
    if (json == null) return const SecurityRequirements();
    final j = Json.of(json);
    return SecurityRequirements(
      isPlatformStaff: j.boolean('is_platform_staff'),
      isBusinessOwner: j.boolean('is_business_owner'),
      hasVerifiedFactor: j.boolean('has_verified_factor'),
      aal: j.strOrNull('aal') ?? 'aal1',
      requiredGlobally: j.boolean('mfa_required_globally'),
    );
  }

  final bool isPlatformStaff;
  final bool isBusinessOwner;
  final bool hasVerifiedFactor;
  final String aal;
  final bool requiredGlobally;

  /// Admins and owners must set up an authenticator app.
  bool get mfaMandatory => isPlatformStaff || isBusinessOwner;
}
