import 'package:meta/meta.dart';

import 'assistance.dart';
import 'enums.dart';
import 'json.dart';

/// What a platform staff member may do, as reported by my_platform_access().
/// Used only to shape navigation; the backend re-checks every action.
@immutable
class PlatformAccess {
  const PlatformAccess({required this.isStaff, this.role, this.permissions = const {}});

  factory PlatformAccess.fromJson(Object? json) {
    final j = Json.of(json);
    return PlatformAccess(
      isStaff: j.boolean('is_staff'),
      role: PlatformRole.tryParse(j.strOrNull('role')),
      permissions: j.strings('permissions').toSet(),
    );
  }

  static const none = PlatformAccess(isStaff: false);

  final bool isStaff;
  final PlatformRole? role;
  final Set<String> permissions;

  /// Platform admins hold everything. Everyone else, super admins included,
  /// holds exactly what the database reports: super admins do not get the
  /// platform-admin-only permissions (user writes and export) unless a
  /// platform admin granted them.
  bool can(String permission) => isStaff && (role == PlatformRole.platformAdmin || permissions.contains(permission));

  bool get isPlatformAdmin => isStaff && role == PlatformRole.platformAdmin;
}

/// Platform permission codes (mirror of public.platform_permissions).
abstract final class PlatformPermission {
  static const adminsManage = 'admins.manage';
  static const settingsManage = 'settings.manage';
  static const auditRead = 'audit.read';
  static const businessesRead = 'businesses.read';
  static const businessesManage = 'businesses.manage';
  static const applicationsReview = 'applications.review';
  static const applicationsRequestInfo = 'applications.request_info';
  static const applicationsDecide = 'applications.decide';
  static const documentsReview = 'documents.review';
  static const documentTypesManage = 'document_types.manage';
  static const stationsManage = 'stations.manage';
  static const stationsSuspend = 'stations.suspend';
  static const bookingsReadAll = 'bookings.read_all';
  static const bookingsOverride = 'bookings.override';
  static const bookingsSupportNotes = 'bookings.support_notes';
  static const reportsOperational = 'reports.operational';
  static const financeRead = 'finance.read';
  static const financeExpensesWrite = 'finance.expenses.write';
  static const financeExpensesApprove = 'finance.expenses.approve';
  static const financeRefundsIssue = 'finance.refunds.issue';
  static const financeSettingsManage = 'finance.settings.manage';
  static const notificationsBroadcast = 'notifications.broadcast';
  static const locationsManage = 'locations.manage';
  static const connectorsManage = 'connectors.manage';
  static const vehiclesManage = 'vehicles.manage';
  static const garagesManage = 'garages.manage';
  static const restaurantsManage = 'restaurants.manage';
  static const assistanceReadAll = 'assistance.read_all';
  static const assistanceOverride = 'assistance.override';
  static const usersRead = 'users.read';
  static const usersManage = 'users.manage';
  static const usersExport = 'users.export';
  static const securityRead = 'security.read';
  static const securityManage = 'security.manage';
  static const supportRead = 'support.tickets.read';
  static const supportHandle = 'support.tickets.handle';
  static const supportManage = 'support.tickets.manage';
}

/// One business the signed-in user belongs to (my_business_access()).
@immutable
class BusinessAccess {
  const BusinessAccess({
    required this.businessId,
    required this.businessName,
    required this.businessStatus,
    required this.memberId,
    required this.role,
    required this.permissions,
    required this.stationIds,
    this.businessStatusReason,
    this.capabilities = const {BusinessCapability.charging},
    this.garageIds = const [],
    this.restaurantIds = const [],
    this.companyId,
    this.companyName,
  });

  factory BusinessAccess.fromJson(Object? json) {
    final j = Json.of(json);
    return BusinessAccess(
      businessId: j.str('business_id'),
      businessName: j.str('business_name'),
      businessStatus: BusinessStatus.parse(j.strOrNull('business_status')),
      businessStatusReason: j.strOrNull('business_status_reason'),
      memberId: j.str('member_id'),
      role: BusinessMemberRole.parse(j.strOrNull('role')),
      permissions: j.strings('permissions').map(BusinessPermission.tryParse).whereType<BusinessPermission>().toSet(),
      stationIds: j.strings('station_ids'),
      capabilities: j['capabilities'] is List
          ? j.strings('capabilities').map(BusinessCapability.tryParse).whereType<BusinessCapability>().toSet()
          : const {BusinessCapability.charging},
      garageIds: j['garage_ids'] is List ? j.strings('garage_ids') : const [],
      restaurantIds: j['restaurant_ids'] is List ? j.strings('restaurant_ids') : const [],
      companyId: j.strOrNull('company_id'),
      companyName: j.strOrNull('company_name'),
    );
  }

  final String businessId;
  final String businessName;
  final BusinessStatus businessStatus;
  final String? businessStatusReason;
  final String memberId;
  final BusinessMemberRole role;
  final Set<BusinessPermission> permissions;
  final List<String> stationIds;

  /// What the business offers (charging stations, a roadside garage or both).
  final Set<BusinessCapability> capabilities;

  /// Garages this member works at (owner: all garages of the business).
  final List<String> garageIds;

  /// Restaurants this member works at (owner: all restaurants of the business).
  final List<String> restaurantIds;

  /// The franchise company (brand) this business belongs to, if any.
  final String? companyId;
  final String? companyName;

  bool get isOwner => role == BusinessMemberRole.owner;

  bool get offersCharging => capabilities.contains(BusinessCapability.charging);
  bool get offersGarage => capabilities.contains(BusinessCapability.garage);
  bool get offersRestaurant => capabilities.contains(BusinessCapability.restaurant);

  /// Shows charging screens: the business offers charging and the member is
  /// not garage-only.
  bool get showsCharging =>
      offersCharging && role != BusinessMemberRole.mechanic && role != BusinessMemberRole.restaurantStaff;

  /// Shows roadside screens.
  bool get showsGarage => offersGarage && (isOwner || permissions.any(BusinessPermission.garagePermissions.contains));

  /// Shows restaurant screens.
  bool get showsRestaurant =>
      offersRestaurant && (isOwner || permissions.any(BusinessPermission.restaurantPermissions.contains));

  bool canRestaurant(BusinessPermission permission, {String? restaurantId}) {
    if (isOwner) return true;
    if (!permissions.contains(permission)) return false;
    return restaurantId == null || restaurantIds.contains(restaurantId);
  }

  bool canGarage(BusinessPermission permission, {String? garageId}) {
    if (isOwner) return true;
    if (!permissions.contains(permission)) return false;
    return garageId == null || garageIds.contains(garageId);
  }

  bool get isStationStaff => role == BusinessMemberRole.stationStaff;

  bool can(BusinessPermission permission, {String? stationId}) {
    if (isOwner) return true;
    if (!permissions.contains(permission)) return false;
    if (isStationStaff && !BusinessPermission.staffCeiling.contains(permission)) return false;
    return stationId == null || stationIds.contains(stationId);
  }
}
