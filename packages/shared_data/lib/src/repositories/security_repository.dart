import 'package:shared_models/shared_models.dart';

import 'base.dart';

/// Admin "Suspicious activity" page (security.read / security.manage).
class SecurityRepository extends Repository {
  SecurityRepository(super.client);

  Future<SecurityOverview> overview() async => SecurityOverview.fromJson(await rpc<Object?>('admin_security_overview'));

  Future<List<SecurityEvent>> events({String? kind, String? severity, bool unreviewedOnly = false, int limit = 100, int offset = 0}) async {
    final list = await rpc<List<dynamic>?>('admin_list_security_events', {
      'p_kind': kind,
      'p_severity': severity,
      'p_unreviewed_only': unreviewedOnly,
      'p_limit': limit,
      'p_offset': offset,
    });
    return (list ?? const []).map(SecurityEvent.fromJson).toList();
  }

  Future<void> markReviewed(String id) => rpc<void>('admin_review_security_event', {'p_id': id});

  Future<List<SecurityBlock>> blocks({bool activeOnly = true}) async {
    final list = await rpc<List<dynamic>?>('admin_list_security_blocks', {'p_active_only': activeOnly});
    return (list ?? const []).map(SecurityBlock.fromJson).toList();
  }

  /// [hours] null or 0 = until unblocked.
  Future<void> block({required String kind, required String value, required String reason, int? hours}) =>
      rpc<Object?>('admin_block', {'p_kind': kind, 'p_value': value.trim(), 'p_reason': reason.trim(), 'p_hours': hours});

  Future<void> unblock(String id) => rpc<void>('admin_unblock', {'p_id': id});

  Future<List<LoginAttempt>> loginAttempts({String? email, bool failedOnly = false, int limit = 100}) async {
    final list = await rpc<List<dynamic>?>('admin_list_login_attempts', {
      'p_email': (email?.trim().isEmpty ?? true) ? null : email!.trim(),
      'p_failed_only': failedOnly,
      'p_limit': limit,
    });
    return (list ?? const []).map(LoginAttempt.fromJson).toList();
  }

  Future<void> setMfaRequired(bool required) => rpc<void>('admin_set_mfa_required', {'p_required': required});

  /// Lost phone: removes the user's authenticator so they set it up again.
  Future<int> resetMfa(String userId, String reason) async =>
      (await rpc<num?>('admin_reset_mfa', {'p_user': userId, 'p_reason': reason.trim()}))?.toInt() ?? 0;
}
