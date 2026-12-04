import 'package:shared_models/shared_models.dart';

import '../failure.dart';
import 'base.dart';

/// Platform administration. Every method is permission-checked again in the
/// database; the Admin Panel only hides what the caller cannot use.
class AdminRepository extends Repository {
  AdminRepository(super.client);

  Future<DashboardMetrics> dashboard({
    required DateTime from,
    required DateTime to,
    String? state,
    String? city,
    String? businessId,
    String? stationId,
  }) async =>
      DashboardMetrics.fromJson(await rpc<Object?>('get_admin_dashboard', {
        'p_from': Repository.date(from),
        'p_to': Repository.date(to),
        'p_state': state,
        'p_city': city,
        'p_business_id': businessId,
        'p_station_id': stationId,
      }));

  // ---- Businesses and stations ---------------------------------------------------

  Future<List<Business>> businesses({String? search, BusinessStatus? status}) {
    var q = client.from('businesses').select();
    if (status != null) q = q.eq('status', status.wire);
    final s = search?.trim();
    if (s != null && s.isNotEmpty) {
      final safe = s.replaceAll(RegExp(r'[%,()*]'), ' ');
      q = q.or('legal_name.ilike.%$safe%,display_name.ilike.%$safe%,contact_email.ilike.%$safe%');
    }
    return rows(q.order('created_at', ascending: false).limit(200), Business.fromJson);
  }

  Future<List<Station>> stations({String? businessId, StationStatus? status, String? state, String? city, String? search}) {
    var q = client.from('stations').select();
    if (businessId != null) q = q.eq('business_id', businessId);
    if (status != null) q = q.eq('status', status.wire);
    if (state != null) q = q.eq('state', state);
    if (city != null) q = q.ilike('city', city);
    final s = search?.trim();
    if (s != null && s.isNotEmpty) q = q.ilike('name', '%${s.replaceAll(RegExp(r'[%,()*]'), ' ')}%');
    return rows(q.order('created_at', ascending: false).limit(300), Station.fromJson);
  }

  Future<Map<String, dynamic>> suspendStation(String stationId, String reason, {required bool cancelFutureBookings}) =>
      rpc<Map<String, dynamic>>('suspend_station',
          {'p_station_id': stationId, 'p_reason': reason, 'p_cancel_future_bookings': cancelFutureBookings});

  Future<void> reactivateStation(String stationId, String note) =>
      rpc<void>('reactivate_station', {'p_station_id': stationId, 'p_note': note});

  Future<Map<String, dynamic>> deactivateStation(String stationId, String reason) =>
      rpc<Map<String, dynamic>>('deactivate_station', {'p_station_id': stationId, 'p_reason': reason});

  /// Every charging point with its station, for the dashboard drill-down.
  /// [maintenance] keeps points in maintenance or out of service.
  Future<List<({ChargingPoint point, String stationName, String city, StationStatus stationStatus})>> chargingPoints(
      {bool maintenance = false, String? search}) async {
    var q = client.from('charging_points').select('*, charging_connectors(*), stations!inner(name, city, status)').isFilter('archived_at', null);
    if (maintenance) q = q.inFilter('operational_status', ['maintenance', 'out_of_service']);
    if (search != null && search.trim().isNotEmpty) {
      q = q.ilike('stations.name', '%${search.trim().replaceAll(RegExp(r'[%,()*]'), ' ')}%');
    }
    final list = await guard(() => q.order('station_id').order('code').limit(1000));
    return [
      for (final r in list)
        (
          point: ChargingPoint.fromJson(r),
          stationName: ((r['stations'] as Map?)?['name'] as String?) ?? 'Station',
          city: ((r['stations'] as Map?)?['city'] as String?) ?? '',
          stationStatus: StationStatus.parse((r['stations'] as Map?)?['status'] as String?),
        ),
    ];
  }

  // ---- Users (customers, station teams, garage teams) ----------------------------------
  //
  // Reading needs users.read; editing users.manage and exporting users.export,
  // which only platform admins hold unless one granted them.

  Future<AdminUserPage> users(UserKind kind, {String? search, int limit = 50, int offset = 0}) async =>
      AdminUserPage.fromJson(await rpc<Object?>('admin_list_users',
          {'p_kind': kind.wire, 'p_search': search, 'p_limit': limit, 'p_offset': offset}));

  Future<AdminUserCounts> userCounts() async => AdminUserCounts.fromJson(await rpc<Object?>('admin_user_counts'));

  Future<AdminUserDetail> user(String userId) async =>
      AdminUserDetail.fromJson(await rpc<Object?>('admin_get_user', {'p_user_id': userId}));

  /// Customers' "Report a problem" submissions (stations.manage), newest first.
  Future<List<CustomerReport>> customerReports({String? status}) async =>
      ((await rpc<Object?>('admin_list_customer_reports', {'p_status': status})) as List? ?? const [])
          .map(CustomerReport.fromJson)
          .toList();

  /// open, acknowledged or resolved; the note is kept with the report (audited).
  Future<void> setCustomerReportStatus(String id, String status, {String? note}) =>
      rpc<void>('admin_set_customer_report_status', {'p_id': id, 'p_status': status, 'p_note': note});

  Future<List<DeletionRequest>> deletionRequests() async =>
      ((await rpc<Object?>('admin_list_deletion_requests')) as List? ?? const []).map(DeletionRequest.fromJson).toList();

  Future<void> updateUserName(String userId, String fullName, String reason) =>
      rpc<void>('admin_update_user_name', {'p_user_id': userId, 'p_full_name': fullName, 'p_reason': reason});

  Future<void> setMemberActive(String memberId, {required bool active, required String reason}) =>
      rpc<void>('admin_set_member_status', {'p_member_id': memberId, 'p_active': active, 'p_reason': reason});

  Future<void> decideDeletion(String requestId, {required bool approve, required String note}) =>
      rpc<void>('admin_decide_account_deletion', {'p_request_id': requestId, 'p_approve': approve, 'p_note': note});

  Future<List<AdminUserRow>> exportUsers(UserKind kind, {String? search}) async =>
      ((await rpc<Object?>('admin_export_users', {'p_kind': kind.wire, 'p_search': search})) as List? ?? const [])
          .map(AdminUserRow.fromJson)
          .toList();

  // ---- Platform staff -------------------------------------------------------------

  Future<List<StaffMember>> staff() => rows(
        client
            .from('platform_staff')
            .select('*, profiles!platform_staff_user_id_fkey(full_name, email), '
                'platform_staff_permission_overrides!platform_staff_permission_overrides_user_id_fkey(permission, granted)')
            .order('created_at'),
        StaffMember.fromJson,
      );

  Future<String?> findUserIdByEmail(String email) async {
    final r = await guard(() => client.from('profiles').select('id').eq('email', email.trim().toLowerCase()).maybeSingle());
    return r?['id'] as String?;
  }

  Future<void> grantRole(String userId, PlatformRole role) =>
      rpc<void>('grant_platform_role', {'p_user_id': userId, 'p_role': role.wire});

  Future<void> revokeRole(String userId, String reason) =>
      rpc<void>('revoke_platform_role', {'p_user_id': userId, 'p_reason': reason});

  /// [granted] null removes the override so the role default applies.
  Future<void> setPermissionOverride(String userId, String permission, bool? granted) => rpc<void>(
      'set_platform_permission_override', {'p_user_id': userId, 'p_permission': permission, 'p_granted': granted});

  Future<List<Map<String, dynamic>>> permissions() =>
      guard(() => client.from('platform_permissions').select().order('code'));

  // ---- Settings and audit -------------------------------------------------------------

  Future<List<Map<String, dynamic>>> settings() => guard(() => client.from('platform_settings').select().order('key'));

  Future<void> updateSetting(String key, Object value, String reason) =>
      rpc<void>('update_platform_setting', {'p_key': key, 'p_value': value, 'p_reason': reason});

  Future<List<AuditEntry>> audit({String? entityType, String? entityId, String? action, int limit = 100, int offset = 0}) {
    var q = client.from('audit_logs').select();
    if (entityType != null) q = q.eq('entity_type', entityType);
    if (entityId != null) q = q.eq('entity_id', entityId);
    if (action != null && action.isNotEmpty) q = q.ilike('action', '%${action.replaceAll(RegExp(r'[%,()*]'), ' ')}%');
    return rows(q.order('occurred_at', ascending: false).range(offset, offset + limit - 1), AuditEntry.fromJson);
  }
}
