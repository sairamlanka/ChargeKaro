import 'package:meta/meta.dart';

import 'assistance.dart';
import 'enums.dart';
import 'json.dart';

/// Tabs of the admin Users area (wire value of admin_list_users p_kind).
enum UserKind with WireEnum {
  retail('retail', 'Retailer'),
  station('station', 'Power station'),
  garage('garage', 'Garage');

  const UserKind(this.wire, this.label);
  @override
  final String wire;
  @override
  final String label;

  static UserKind parse(String? wire) {
    for (final v in values) {
      if (v.wire == wire) return v;
    }
    return retail;
  }
}

/// One row of admin_list_users / admin_export_users. Retail rows describe a
/// person; station and garage rows describe one business membership.
@immutable
class AdminUserRow {
  const AdminUserRow({
    required this.kind,
    required this.userId,
    required this.createdAt,
    this.fullName,
    this.phone,
    this.email,
    this.deletedAt,
    this.bookingsTotal = 0,
    this.bookingsCompleted = 0,
    this.lastBookingAt,
    this.assistanceTotal = 0,
    this.deletionRequestedAt,
    this.memberId,
    this.role,
    this.memberActive = true,
    this.memberSince,
    this.businessId,
    this.businessName,
    this.businessStatus,
    this.capabilities = const {},
    this.stationCount = 0,
    this.garageCount = 0,
  });

  factory AdminUserRow.fromJson(Object? json) {
    final j = Json.of(json);
    final kind = UserKind.parse(j.strOrNull('kind'));
    final deletion = j.objectOrNull('deletion_request');
    return AdminUserRow(
      kind: kind,
      userId: j.str('user_id'),
      fullName: j.strOrNull('full_name'),
      phone: j.strOrNull('phone'),
      email: j.strOrNull('email'),
      createdAt: j.dateTime('created_at'),
      deletedAt: j.dateTimeOrNull('deleted_at'),
      bookingsTotal: j.integer('bookings_total', 0),
      bookingsCompleted: j.integer('bookings_completed', 0),
      lastBookingAt: j.dateTimeOrNull('last_booking_at'),
      assistanceTotal: j.integer('assistance_total', 0),
      deletionRequestedAt: deletion?.dateTimeOrNull('created_at'),
      memberId: j.strOrNull('member_id'),
      role: j.strOrNull('role') == null ? null : BusinessMemberRole.parse(j.strOrNull('role')),
      memberActive: (j.strOrNull('member_status') ?? 'active') == 'active',
      memberSince: j.dateTimeOrNull('member_since'),
      businessId: j.strOrNull('business_id'),
      businessName: j.strOrNull('business_name'),
      businessStatus: j.strOrNull('business_status') == null ? null : BusinessStatus.parse(j.strOrNull('business_status')),
      capabilities: j['capabilities'] is List
          ? j.strings('capabilities').map(BusinessCapability.tryParse).whereType<BusinessCapability>().toSet()
          : const {},
      stationCount: j.integer('station_count', 0),
      garageCount: j.integer('garage_count', 0),
    );
  }

  final UserKind kind;
  final String userId;
  final String? fullName;
  final String? phone;
  final String? email;
  final DateTime createdAt;
  final DateTime? deletedAt;

  // Retail
  final int bookingsTotal;
  final int bookingsCompleted;
  final DateTime? lastBookingAt;
  final int assistanceTotal;
  final DateTime? deletionRequestedAt;

  // Station / garage membership
  final String? memberId;
  final BusinessMemberRole? role;
  final bool memberActive;
  final DateTime? memberSince;
  final String? businessId;
  final String? businessName;
  final BusinessStatus? businessStatus;
  final Set<BusinessCapability> capabilities;
  final int stationCount;
  final int garageCount;

  bool get isDeleted => deletedAt != null;

  String get displayName => fullName ?? email ?? phone ?? (isDeleted ? 'Deleted user' : 'Unnamed');
}

/// One page of users plus the total that match.
@immutable
class AdminUserPage {
  const AdminUserPage({required this.total, required this.rows});

  factory AdminUserPage.fromJson(Object? json) {
    final j = Json.of(json);
    return AdminUserPage(
      total: j.integer('total', 0),
      rows: (j['rows'] as List? ?? const []).map(AdminUserRow.fromJson).toList(growable: false),
    );
  }

  final int total;
  final List<AdminUserRow> rows;
}

@immutable
class AdminUserCounts {
  const AdminUserCounts({this.retail = 0, this.station = 0, this.garage = 0, this.deletionPending = 0});

  factory AdminUserCounts.fromJson(Object? json) {
    final j = Json.of(json);
    return AdminUserCounts(
      retail: j.integer('retail', 0),
      station: j.integer('station', 0),
      garage: j.integer('garage', 0),
      deletionPending: j.integer('deletion_pending', 0),
    );
  }

  final int retail;
  final int station;
  final int garage;
  final int deletionPending;

  int of(UserKind k) => switch (k) {
    UserKind.retail => retail,
    UserKind.station => station,
    UserKind.garage => garage,
  };
}

@immutable
class UserMembership {
  const UserMembership({
    required this.memberId,
    required this.businessId,
    required this.businessName,
    required this.businessStatus,
    required this.role,
    required this.active,
    this.capabilities = const {},
    this.memberSince,
    this.stations = const [],
    this.garages = const [],
  });

  factory UserMembership.fromJson(Object? json) {
    final j = Json.of(json);
    return UserMembership(
      memberId: j.str('member_id'),
      businessId: j.str('business_id'),
      businessName: j.strOrNull('business_name') ?? 'Business',
      businessStatus: BusinessStatus.parse(j.strOrNull('business_status')),
      role: BusinessMemberRole.parse(j.strOrNull('role')),
      active: (j.strOrNull('member_status') ?? 'active') == 'active',
      capabilities: j['capabilities'] is List
          ? j.strings('capabilities').map(BusinessCapability.tryParse).whereType<BusinessCapability>().toSet()
          : const {},
      memberSince: j.dateTimeOrNull('member_since'),
      stations: j['stations'] is List ? j.strings('stations') : const [],
      garages: j['garages'] is List ? j.strings('garages') : const [],
    );
  }

  final String memberId;
  final String businessId;
  final String businessName;
  final BusinessStatus businessStatus;
  final BusinessMemberRole role;
  final bool active;
  final Set<BusinessCapability> capabilities;
  final DateTime? memberSince;
  final List<String> stations;
  final List<String> garages;
}

@immutable
class DeletionRequest {
  const DeletionRequest({
    required this.id,
    required this.status,
    required this.createdAt,
    this.userId,
    this.reason,
    this.processedAt,
    this.fullName,
    this.phone,
    this.email,
    this.activeBookings = 0,
  });

  factory DeletionRequest.fromJson(Object? json) {
    final j = Json.of(json);
    return DeletionRequest(
      id: j.str('id'),
      userId: j.strOrNull('user_id'),
      status: j.strOrNull('status') ?? 'pending',
      reason: j.strOrNull('reason'),
      createdAt: j.dateTime('created_at'),
      processedAt: j.dateTimeOrNull('processed_at'),
      fullName: j.strOrNull('full_name'),
      phone: j.strOrNull('phone'),
      email: j.strOrNull('email'),
      activeBookings: j.integer('active_bookings', 0),
    );
  }

  final String id;
  final String? userId;

  /// pending, completed (approved) or cancelled (rejected).
  final String status;
  final String? reason;
  final DateTime createdAt;
  final DateTime? processedAt;
  final String? fullName;
  final String? phone;
  final String? email;
  final int activeBookings;

  String get statusLabel => switch (status) {
    'completed' => 'Approved',
    'cancelled' => 'Rejected',
    _ => 'Pending',
  };
}

@immutable
class UserBookingSummary {
  const UserBookingSummary({required this.reference, required this.status, required this.slotStart, required this.stationName});

  factory UserBookingSummary.fromJson(Object? json) {
    final j = Json.of(json);
    return UserBookingSummary(
      reference: j.str('reference'),
      status: BookingStatus.parse(j.strOrNull('status')),
      slotStart: j.dateTime('slot_start'),
      stationName: j.strOrNull('station_name') ?? '',
    );
  }

  final String reference;
  final BookingStatus status;
  final DateTime slotStart;
  final String stationName;
}

/// admin_get_user().
@immutable
class AdminUserDetail {
  const AdminUserDetail({
    required this.userId,
    required this.createdAt,
    this.fullName,
    this.phone,
    this.email,
    this.receiptEmail,
    this.deletedAt,
    this.platformRole,
    this.memberships = const [],
    this.bookingsTotal = 0,
    this.bookingsCompleted = 0,
    this.bookingsCancelled = 0,
    this.bookingsNoShow = 0,
    this.recentBookings = const [],
    this.assistanceTotal = 0,
    this.deletionRequests = const [],
  });

  factory AdminUserDetail.fromJson(Object? json) {
    final j = Json.of(json);
    final b = j.objectOrNull('bookings');
    return AdminUserDetail(
      userId: j.str('user_id'),
      fullName: j.strOrNull('full_name'),
      phone: j.strOrNull('phone'),
      email: j.strOrNull('email'),
      receiptEmail: j.strOrNull('receipt_email'),
      createdAt: j.dateTime('created_at'),
      deletedAt: j.dateTimeOrNull('deleted_at'),
      platformRole: PlatformRole.tryParse(j.strOrNull('platform_role')),
      memberships: (j['memberships'] as List? ?? const []).map(UserMembership.fromJson).toList(growable: false),
      bookingsTotal: b?.integer('total', 0) ?? 0,
      bookingsCompleted: b?.integer('completed', 0) ?? 0,
      bookingsCancelled: b?.integer('cancelled', 0) ?? 0,
      bookingsNoShow: b?.integer('no_show', 0) ?? 0,
      recentBookings: (b?['recent'] as List? ?? const []).map(UserBookingSummary.fromJson).toList(growable: false),
      assistanceTotal: j.integer('assistance_total', 0),
      deletionRequests: (j['deletion_requests'] as List? ?? const []).map(DeletionRequest.fromJson).toList(growable: false),
    );
  }

  final String userId;
  final String? fullName;
  final String? phone;
  final String? email;
  final String? receiptEmail;
  final DateTime createdAt;
  final DateTime? deletedAt;
  final PlatformRole? platformRole;
  final List<UserMembership> memberships;
  final int bookingsTotal;
  final int bookingsCompleted;
  final int bookingsCancelled;
  final int bookingsNoShow;
  final List<UserBookingSummary> recentBookings;
  final int assistanceTotal;
  final List<DeletionRequest> deletionRequests;

  DeletionRequest? get pendingDeletion {
    for (final d in deletionRequests) {
      if (d.status == 'pending') return d;
    }
    return null;
  }
}
