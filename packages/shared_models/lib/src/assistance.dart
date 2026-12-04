/// Roadside assistance: garages, customer requests and the garage's view of
/// them. Mirrors supabase/migrations/20261105000200_garages.sql and
/// 20261105000300_assistance.sql.
library;

import 'package:meta/meta.dart';

import 'enums.dart';
import 'json.dart';
import 'money.dart';

T _wire<T extends WireEnum>(List<T> values, String? wire, T fallback) {
  for (final v in values) {
    if (v.wire == wire) return v;
  }
  return fallback;
}

/// What a business offers; drives which tabs the business app shows.
enum BusinessCapability with WireEnum {
  charging('charging', 'Charging stations'),
  garage('garage', 'Roadside assistance garage'),
  restaurant('restaurant', 'Restaurant (food pre-orders)');

  const BusinessCapability(this.wire, this.label);
  @override
  final String wire;
  @override
  final String label;

  static BusinessCapability? tryParse(String? wire) {
    for (final v in values) {
      if (v.wire == wire) return v;
    }
    return null;
  }
}

enum BreakdownType with WireEnum {
  batteryIssue('battery_issue', 'Battery issue'),
  outOfCharge('out_of_charge', 'Out of charge'),
  tyrePuncture('tyre_puncture', 'Tyre puncture'),
  mechanicalIssue('mechanical_issue', 'Mechanical issue'),
  towing('towing', 'Towing'),
  other('other', 'Other');

  const BreakdownType(this.wire, this.label);
  @override
  final String wire;
  @override
  final String label;

  static BreakdownType parse(String? wire) => _wire(values, wire, other);
}

enum AssistVehicleType with WireEnum {
  twoWheeler('two_wheeler', '2-wheeler'),
  threeWheeler('three_wheeler', '3-wheeler'),
  fourWheeler('four_wheeler', 'Car'),
  commercial('commercial', 'Commercial');

  const AssistVehicleType(this.wire, this.label);
  @override
  final String wire;
  @override
  final String label;

  static AssistVehicleType? tryParse(String? wire) {
    for (final v in values) {
      if (v.wire == wire) return v;
    }
    return null;
  }
}

enum GarageStatus with WireEnum {
  draft('draft', 'Draft'),
  pendingVerification('pending_verification', 'Waiting for verification'),
  active('active', 'Verified'),
  rejected('rejected', 'Needs changes'),
  suspended('suspended', 'Suspended'),
  deactivated('deactivated', 'Closed');

  const GarageStatus(this.wire, this.label);
  @override
  final String wire;
  @override
  final String label;

  static GarageStatus parse(String? wire) => _wire(values, wire, draft);
}

enum AssistanceStatus with WireEnum {
  searching('searching', 'Finding a garage'),
  noResponse('no_response', 'No garage accepted'),
  accepted('accepted', 'Accepted'),
  onTheWay('on_the_way', 'On the way'),
  arrived('arrived', 'Arrived'),
  inspectionStarted('inspection_started', 'Inspection started'),
  estimateShared('estimate_shared', 'Estimate shared'),
  serviceInProgress('service_in_progress', 'Service in progress'),
  completed('completed', 'Completed'),
  garageCancelled('garage_cancelled', 'Garage cancelled'),
  cancelledByCustomer('cancelled_by_customer', 'Cancelled by you'),
  cancelledByAdmin('cancelled_by_admin', 'Cancelled by support'),
  expired('expired', 'Closed');

  const AssistanceStatus(this.wire, this.label);
  @override
  final String wire;
  @override
  final String label;

  static AssistanceStatus parse(String? wire) => _wire(values, wire, expired);

  /// A garage is working on it.
  bool get isAssigned => const {accepted, onTheWay, arrived, inspectionStarted, estimateShared, serviceInProgress}.contains(this);

  /// Still the customer's open request.
  bool get isOpen => isAssigned || const {searching, noResponse, garageCancelled}.contains(this);

  bool get isClosed => !isOpen;

  /// Garage-side steps in order (used for timelines and the next-step button).
  static const jobSteps = [accepted, onTheWay, arrived, inspectionStarted, estimateShared, serviceInProgress, completed];

  /// The next step a garage can take from here, or null.
  AssistanceStatus? get nextGarageStep => switch (this) {
        accepted => onTheWay,
        onTheWay => arrived,
        arrived => inspectionStarted,
        inspectionStarted => estimateShared,
        estimateShared => serviceInProgress,
        serviceInProgress => completed,
        _ => null,
      };
}

/// Reasons offered in the cancel sheets. Codes are free-form on the server.
abstract final class AssistCancelReasons {
  static const customer = <String, String>{
    'got_help_elsewhere': 'Got help elsewhere',
    'issue_resolved': 'Vehicle is working again',
    'waiting_too_long': 'Waiting too long',
    'wrong_location': 'Wrong location',
    'changed_mind': 'Changed my mind',
    'other': 'Other',
  };
  static const garage = <String, String>{
    'vehicle_problem': 'Our vehicle broke down',
    'no_mechanic': 'No mechanic available',
    'too_far': 'Too far / traffic',
    'customer_unreachable': 'Customer not reachable',
    'parts_unavailable': 'Parts not available',
    'other': 'Other',
  };
  static const garageReject = <String>['Busy right now', 'Too far', 'Service not available', 'Closing soon'];

  static String label(String? code) =>
      customer[code] ?? garage[code] ?? (code == 'timed_out' ? 'No garage found in time' : (code ?? '').replaceAll('_', ' '));
}

@immutable
class GarageDocument {
  const GarageDocument({
    required this.id,
    required this.docType,
    required this.storagePath,
    required this.reviewStatus,
    this.fileName,
    this.reviewNote,
    this.createdAt,
  });

  factory GarageDocument.fromJson(Object? json) {
    final j = Json.of(json);
    return GarageDocument(
      id: j.str('id'),
      docType: j.str('doc_type'),
      storagePath: j.str('storage_path'),
      fileName: j.strOrNull('file_name'),
      reviewStatus: j.strOrNull('review_status') ?? 'pending',
      reviewNote: j.strOrNull('review_note'),
      createdAt: j.dateTimeOrNull('created_at'),
    );
  }

  static const types = <String, String>{
    'owner_id_proof': 'Owner ID proof (Aadhaar / PAN)',
    'shop_photo': 'Photo of the garage',
    'trade_licence': 'Trade licence',
    'gst_certificate': 'GST certificate',
    'other': 'Other document',
  };
  static const required = ['owner_id_proof', 'shop_photo'];

  final String id;
  final String docType;
  final String storagePath;
  final String? fileName;
  final String reviewStatus;
  final String? reviewNote;
  final DateTime? createdAt;

  String get typeLabel => types[docType] ?? docType;
}

@immutable
class GarageStats {
  const GarageStats({
    this.offers = 0,
    this.accepted = 0,
    this.rejected = 0,
    this.ignored = 0,
    this.garageCancellations = 0,
    this.completed = 0,
    this.activeJobs = 0,
    this.avgAcceptSeconds,
  });

  factory GarageStats.fromJson(Object? json) {
    if (json == null) return const GarageStats();
    final j = Json.of(json);
    return GarageStats(
      offers: j.integer('offers', 0),
      accepted: j.integer('accepted', 0),
      rejected: j.integer('rejected', 0),
      ignored: j.integer('ignored', 0),
      garageCancellations: j.integer('garage_cancellations', 0),
      completed: j.integer('completed', 0),
      activeJobs: j.integer('active_jobs', 0),
      avgAcceptSeconds: j.intOrNull('avg_accept_seconds'),
    );
  }

  final int offers;
  final int accepted;
  final int rejected;
  final int ignored;
  final int garageCancellations;
  final int completed;
  final int activeJobs;
  final int? avgAcceptSeconds;

  double? get ignoreRate => offers == 0 ? null : ignored / offers;
  double? get cancelRate => accepted == 0 ? null : garageCancellations / accepted;
}

/// A garage as its business (and admin) sees it.
@immutable
class Garage {
  const Garage({
    required this.id,
    required this.businessId,
    required this.name,
    required this.addressLine1,
    required this.city,
    required this.district,
    required this.state,
    required this.postalCode,
    required this.latitude,
    required this.longitude,
    required this.contactPhone,
    required this.services,
    required this.vehicleTypes,
    required this.maxActiveJobs,
    required this.isOnline,
    required this.openNow,
    required this.status,
    this.businessName,
    this.description,
    this.addressLine2,
    this.opensAt,
    this.closesAt,
    this.autoPausedAt,
    this.offlineUntil,
    this.statusReason,
    this.verifiedAt,
    this.avgRating,
    this.ratingCount = 0,
    this.documents = const [],
    this.stats,
    this.extra = const {},
  });

  factory Garage.fromJson(Object? json) {
    final j = Json.of(json);
    return Garage(
      id: j.str('id'),
      businessId: j.str('business_id'),
      businessName: j.strOrNull('business_name'),
      name: j.str('name'),
      description: j.strOrNull('description'),
      addressLine1: j.strOrNull('address_line1') ?? '',
      addressLine2: j.strOrNull('address_line2'),
      city: j.strOrNull('city') ?? '',
      district: j.strOrNull('district') ?? '',
      state: j.strOrNull('state') ?? '',
      postalCode: j.strOrNull('postal_code') ?? '',
      latitude: j.number('latitude', 0),
      longitude: j.number('longitude', 0),
      contactPhone: j.strOrNull('contact_phone') ?? '',
      services: j.strings('services').map(BreakdownType.parse).toList(),
      vehicleTypes: j.strings('vehicle_types').map(AssistVehicleType.tryParse).whereType<AssistVehicleType>().toList(),
      maxActiveJobs: j.integer('max_active_jobs', 1),
      opensAt: j.strOrNull('opens_at'),
      closesAt: j.strOrNull('closes_at'),
      isOnline: j.boolean('is_online'),
      openNow: j.boolean('open_now', true),
      autoPausedAt: j.dateTimeOrNull('auto_paused_at'),
      offlineUntil: j.dateTimeOrNull('offline_until'),
      status: GarageStatus.parse(j.strOrNull('status')),
      statusReason: j.strOrNull('status_reason'),
      verifiedAt: j.dateTimeOrNull('verified_at'),
      avgRating: j['avg_rating'] == null ? null : j.number('avg_rating'),
      ratingCount: j.integer('rating_count', 0),
      documents: j['documents'] is List ? j.objects('documents').map(GarageDocument.fromJson).toList() : const [],
      stats: j['stats'] == null ? null : GarageStats.fromJson(j['stats']),
      extra: j.map,
    );
  }

  final String id;
  final String businessId;
  final String? businessName;
  final String name;
  final String? description;
  final String addressLine1;
  final String? addressLine2;
  final String city;
  final String district;
  final String state;
  final String postalCode;
  final double latitude;
  final double longitude;
  final String contactPhone;
  final List<BreakdownType> services;
  final List<AssistVehicleType> vehicleTypes;
  final int maxActiveJobs;
  final String? opensAt;
  final String? closesAt;
  final bool isOnline;
  final bool openNow;
  final DateTime? autoPausedAt;

  /// Offline until this time ("out of office"); back online on its own after.
  final DateTime? offlineUntil;
  final GarageStatus status;
  final String? statusReason;
  final DateTime? verifiedAt;
  final double? avgRating;
  final int ratingCount;
  final List<GarageDocument> documents;
  final GarageStats? stats;

  /// The raw JSON, for admin-only fields.
  final Map<String, dynamic> extra;

  bool get isVerified => status == GarageStatus.active;
  bool get is24Hours => opensAt == null;
  String get hoursLabel => is24Hours ? 'Open 24 hours' : '$opensAt - $closesAt';
  String get address => [addressLine1, ?addressLine2, city].join(', ');

  Map<String, dynamic> toInput() => {
        'name': name,
        'description': description,
        'address_line1': addressLine1,
        'address_line2': addressLine2,
        'city': city,
        'district': district,
        'state': state,
        'postal_code': postalCode,
        'latitude': latitude,
        'longitude': longitude,
        'contact_phone': contactPhone,
        'services': services.map((s) => s.wire).toList(),
        'vehicle_types': vehicleTypes.map((v) => v.wire).toList(),
        'max_active_jobs': maxActiveJobs,
        'opens_at': opensAt,
        'closes_at': closesAt,
      };
}

/// A garage in the customer's "near me" list.
@immutable
class NearbyGarage {
  const NearbyGarage({
    required this.id,
    required this.name,
    required this.latitude,
    required this.longitude,
    required this.distanceKm,
    required this.services,
    required this.available,
    required this.openNow,
    this.businessName,
    this.address,
    this.avgRating,
    this.ratingCount = 0,
    this.supportsBreakdown = true,
    this.supportsVehicle = true,
    this.opensAt,
    this.closesAt,
  });

  factory NearbyGarage.fromJson(Object? json) {
    final j = Json.of(json);
    return NearbyGarage(
      id: j.str('id'),
      name: j.str('name'),
      businessName: j.strOrNull('business_name'),
      address: j.strOrNull('address'),
      latitude: j.number('latitude', 0),
      longitude: j.number('longitude', 0),
      distanceKm: j.number('distance_km', 0),
      services: j.strings('services').map(BreakdownType.parse).toList(),
      avgRating: j['avg_rating'] == null ? null : j.number('avg_rating'),
      ratingCount: j.integer('rating_count', 0),
      available: j.boolean('available'),
      openNow: j.boolean('open_now', true),
      supportsBreakdown: j.boolean('supports_breakdown', true),
      supportsVehicle: j.boolean('supports_vehicle', true),
      opensAt: j.strOrNull('opens_at'),
      closesAt: j.strOrNull('closes_at'),
    );
  }

  final String id;
  final String name;
  final String? businessName;
  final String? address;
  final double latitude;
  final double longitude;
  final double distanceKm;
  final List<BreakdownType> services;
  final double? avgRating;
  final int ratingCount;
  final bool available;
  final bool openNow;
  final bool supportsBreakdown;
  final bool supportsVehicle;
  final String? opensAt;
  final String? closesAt;

  bool get canHelp => available && supportsBreakdown && supportsVehicle;
}

@immutable
class AssistGarageInfo {
  const AssistGarageInfo({
    required this.id,
    required this.name,
    required this.contactPhone,
    required this.latitude,
    required this.longitude,
    this.businessName,
    this.address,
    this.avgRating,
    this.ratingCount = 0,
  });

  factory AssistGarageInfo.fromJson(Object? json) {
    final j = Json.of(json);
    return AssistGarageInfo(
      id: j.str('id'),
      name: j.str('name'),
      businessName: j.strOrNull('business_name'),
      contactPhone: j.strOrNull('contact_phone') ?? '',
      address: j.strOrNull('address'),
      latitude: j.number('latitude', 0),
      longitude: j.number('longitude', 0),
      avgRating: j['avg_rating'] == null ? null : j.number('avg_rating'),
      ratingCount: j.integer('rating_count', 0),
    );
  }

  final String id;
  final String name;
  final String? businessName;
  final String contactPhone;
  final String? address;
  final double latitude;
  final double longitude;
  final double? avgRating;
  final int ratingCount;
}

@immutable
class AssistEvent {
  const AssistEvent({required this.toStatus, required this.actorKind, required this.createdAt, this.note, this.garageName});

  factory AssistEvent.fromJson(Object? json) {
    final j = Json.of(json);
    return AssistEvent(
      toStatus: AssistanceStatus.parse(j.strOrNull('to_status')),
      actorKind: j.strOrNull('actor_kind') ?? 'system',
      note: j.strOrNull('note'),
      garageName: j.strOrNull('garage_name'),
      createdAt: j.dateTime('created_at'),
    );
  }

  final AssistanceStatus toStatus;
  final String actorKind;
  final String? note;
  final String? garageName;
  final DateTime createdAt;
}

@immutable
class AssistCancellation {
  const AssistCancellation({required this.cancelledBy, required this.reasonCode, this.note, this.garageName, this.createdAt});

  factory AssistCancellation.fromJson(Object? json) {
    final j = Json.of(json);
    return AssistCancellation(
      cancelledBy: j.strOrNull('cancelled_by') ?? 'system',
      reasonCode: j.strOrNull('reason_code') ?? 'other',
      note: j.strOrNull('note'),
      garageName: j.strOrNull('garage_name'),
      createdAt: j.dateTimeOrNull('created_at'),
    );
  }

  final String cancelledBy;
  final String reasonCode;
  final String? note;
  final String? garageName;
  final DateTime? createdAt;

  String get reasonLabel => AssistCancelReasons.label(reasonCode);
}

@immutable
class AssistReview {
  const AssistReview({required this.rating, this.comment});

  factory AssistReview.fromJson(Object? json) {
    final j = Json.of(json);
    return AssistReview(rating: j.integer('rating', 0), comment: j.strOrNull('comment'));
  }

  final int rating;
  final String? comment;
}

/// The customer's view of a roadside request.
@immutable
class AssistanceRequest {
  const AssistanceRequest({
    required this.id,
    required this.reference,
    required this.status,
    required this.breakdownType,
    required this.latitude,
    required this.longitude,
    required this.searchRadiusKm,
    required this.round,
    required this.secondsLeft,
    required this.garagesNotified,
    required this.garagesPending,
    required this.createdAt,
    this.description,
    this.vehicleType,
    this.vehicleMakeModel,
    this.vehicleNumber,
    this.addressText,
    this.landmark,
    this.contactPhone,
    this.nextRadiusKm,
    this.roundExpiresAt,
    this.garage,
    this.garageLatitude,
    this.garageLongitude,
    this.garageLocationAt,
    this.acceptedAt,
    this.etaMinutes,
    this.estimate,
    this.estimateNote,
    this.estimateStatus,
    this.finalAmount,
    this.completedAt,
    this.lastCancellation,
    this.review,
    this.events = const [],
    this.existing = false,
    this.receivedAt,
  });

  factory AssistanceRequest.fromJson(Object? json) {
    final j = Json.of(json);
    final loc = j.objectOrNull('garage_location');
    return AssistanceRequest(
      id: j.str('id'),
      reference: j.strOrNull('reference') ?? '',
      status: AssistanceStatus.parse(j.strOrNull('status')),
      breakdownType: BreakdownType.parse(j.strOrNull('breakdown_type')),
      description: j.strOrNull('description'),
      vehicleType: AssistVehicleType.tryParse(j.strOrNull('vehicle_type')),
      vehicleMakeModel: j.strOrNull('vehicle_make_model'),
      vehicleNumber: j.strOrNull('vehicle_number'),
      latitude: j.number('latitude', 0),
      longitude: j.number('longitude', 0),
      addressText: j.strOrNull('address_text'),
      landmark: j.strOrNull('landmark'),
      contactPhone: j.strOrNull('contact_phone'),
      searchRadiusKm: j.integer('search_radius_km', 5),
      nextRadiusKm: j.intOrNull('next_radius_km'),
      round: j.integer('round', 1),
      roundExpiresAt: j.dateTimeOrNull('round_expires_at'),
      secondsLeft: j.integer('seconds_left', 0),
      garagesNotified: j.integer('garages_notified', 0),
      garagesPending: j.integer('garages_pending', 0),
      garage: j['garage'] == null ? null : AssistGarageInfo.fromJson(j['garage']),
      garageLatitude: loc?.number('latitude'),
      garageLongitude: loc?.number('longitude'),
      garageLocationAt: loc?.dateTimeOrNull('updated_at'),
      acceptedAt: j.dateTimeOrNull('accepted_at'),
      etaMinutes: j.intOrNull('eta_minutes'),
      estimate: j['estimate_amount_paise'] == null ? null : Money(j.integer('estimate_amount_paise')),
      estimateNote: j.strOrNull('estimate_note'),
      estimateStatus: j.strOrNull('estimate_status'),
      finalAmount: j['final_amount_paise'] == null ? null : Money(j.integer('final_amount_paise')),
      completedAt: j.dateTimeOrNull('completed_at'),
      createdAt: j.dateTime('created_at'),
      lastCancellation: j['last_cancellation'] == null ? null : AssistCancellation.fromJson(j['last_cancellation']),
      review: j['review'] == null ? null : AssistReview.fromJson(j['review']),
      events: j['events'] is List ? j.objects('events').map(AssistEvent.fromJson).toList() : const [],
      existing: j.boolean('existing'),
      receivedAt: DateTime.now(),
    );
  }

  final String id;
  final String reference;
  final AssistanceStatus status;
  final BreakdownType breakdownType;
  final String? description;
  final AssistVehicleType? vehicleType;
  final String? vehicleMakeModel;
  final String? vehicleNumber;
  final double latitude;
  final double longitude;
  final String? addressText;
  final String? landmark;
  final String? contactPhone;
  final int searchRadiusKm;
  final int? nextRadiusKm;
  final int round;
  final DateTime? roundExpiresAt;

  /// Seconds left in the current round when the server answered.
  final int secondsLeft;
  final int garagesNotified;
  final int garagesPending;
  final AssistGarageInfo? garage;
  final double? garageLatitude;
  final double? garageLongitude;
  final DateTime? garageLocationAt;
  final DateTime? acceptedAt;
  final int? etaMinutes;
  final Money? estimate;
  final String? estimateNote;
  final String? estimateStatus;
  final Money? finalAmount;
  final DateTime? completedAt;
  final DateTime createdAt;
  final AssistCancellation? lastCancellation;
  final AssistReview? review;
  final List<AssistEvent> events;

  /// create_assistance_request returned an earlier open request.
  final bool existing;

  /// Local time the answer arrived; the countdown runs from here so a wrong
  /// phone clock does not matter.
  final DateTime? receivedAt;

  /// Seconds left right now, counted locally from [secondsLeft].
  int secondsLeftNow([DateTime? now]) {
    if (status != AssistanceStatus.searching || receivedAt == null) return 0;
    final passed = (now ?? DateTime.now()).difference(receivedAt!).inSeconds;
    return (secondsLeft - passed).clamp(0, secondsLeft);
  }

  bool get estimatePending => status == AssistanceStatus.estimateShared && estimateStatus == 'pending';
  bool get canCancel => status.isOpen && status != AssistanceStatus.serviceInProgress;
  bool get canRate => status == AssistanceStatus.completed && review == null;
}

/// A request as a garage sees it: an incoming offer or an assigned job.
@immutable
class GarageRequest {
  const GarageRequest({
    required this.id,
    required this.reference,
    required this.status,
    required this.garageId,
    required this.isAssigned,
    required this.breakdownType,
    required this.distanceKm,
    required this.latitude,
    required this.longitude,
    required this.locationExact,
    required this.secondsLeft,
    required this.createdAt,
    this.offerId,
    this.offerStatus,
    this.offerExpiresAt,
    this.description,
    this.vehicleType,
    this.vehicleMakeModel,
    this.vehicleNumber,
    this.area,
    this.landmark,
    this.locationSource,
    this.locationAccuracyM,
    this.customerName,
    this.customerPhone,
    this.acceptedAt,
    this.etaMinutes,
    this.estimate,
    this.estimateNote,
    this.estimateStatus,
    this.finalAmount,
    this.completedAt,
    this.updatedAt,
    this.review,
    this.cancellation,
    this.receivedAt,
  });

  factory GarageRequest.fromJson(Object? json) {
    final j = Json.of(json);
    return GarageRequest(
      id: j.str('id'),
      reference: j.strOrNull('reference') ?? '',
      status: AssistanceStatus.parse(j.strOrNull('status')),
      garageId: j.str('garage_id'),
      isAssigned: j.boolean('is_assigned'),
      offerId: j.strOrNull('offer_id'),
      offerStatus: j.strOrNull('offer_status'),
      offerExpiresAt: j.dateTimeOrNull('offer_expires_at'),
      secondsLeft: j.integer('seconds_left', 0),
      distanceKm: j.number('distance_km', 0),
      breakdownType: BreakdownType.parse(j.strOrNull('breakdown_type')),
      description: j.strOrNull('description'),
      vehicleType: AssistVehicleType.tryParse(j.strOrNull('vehicle_type')),
      vehicleMakeModel: j.strOrNull('vehicle_make_model'),
      vehicleNumber: j.strOrNull('vehicle_number'),
      area: j.strOrNull('area'),
      latitude: j.number('latitude', 0),
      longitude: j.number('longitude', 0),
      locationExact: j.boolean('location_exact'),
      locationSource: j.strOrNull('location_source'),
      locationAccuracyM: j.intOrNull('location_accuracy_m'),
      landmark: j.strOrNull('landmark'),
      customerName: j.strOrNull('customer_name'),
      customerPhone: j.strOrNull('customer_phone'),
      acceptedAt: j.dateTimeOrNull('accepted_at'),
      etaMinutes: j.intOrNull('eta_minutes'),
      estimate: j['estimate_amount_paise'] == null ? null : Money(j.integer('estimate_amount_paise')),
      estimateNote: j.strOrNull('estimate_note'),
      estimateStatus: j.strOrNull('estimate_status'),
      finalAmount: j['final_amount_paise'] == null ? null : Money(j.integer('final_amount_paise')),
      completedAt: j.dateTimeOrNull('completed_at'),
      createdAt: j.dateTime('created_at'),
      updatedAt: j.dateTimeOrNull('updated_at'),
      review: j['review'] == null ? null : AssistReview.fromJson(j['review']),
      cancellation: j['cancellation'] == null ? null : AssistCancellation.fromJson(j['cancellation']),
      receivedAt: DateTime.now(),
    );
  }

  final String id;
  final String reference;
  final AssistanceStatus status;
  final String garageId;
  final bool isAssigned;
  final String? offerId;
  final String? offerStatus;
  final DateTime? offerExpiresAt;
  final int secondsLeft;
  final double distanceKm;
  final BreakdownType breakdownType;
  final String? description;
  final AssistVehicleType? vehicleType;
  final String? vehicleMakeModel;
  final String? vehicleNumber;
  final String? area;
  final double latitude;
  final double longitude;
  final bool locationExact;
  final String? locationSource;
  final int? locationAccuracyM;
  final String? landmark;
  final String? customerName;
  final String? customerPhone;
  final DateTime? acceptedAt;
  final int? etaMinutes;
  final Money? estimate;
  final String? estimateNote;
  final String? estimateStatus;
  final Money? finalAmount;
  final DateTime? completedAt;
  final DateTime createdAt;
  final DateTime? updatedAt;
  final AssistReview? review;
  final AssistCancellation? cancellation;
  final DateTime? receivedAt;

  bool get isPendingOffer => offerStatus == 'pending' && status == AssistanceStatus.searching && !isAssigned;

  int secondsLeftNow([DateTime? now]) {
    if (!isPendingOffer || receivedAt == null) return 0;
    final passed = (now ?? DateTime.now()).difference(receivedAt!).inSeconds;
    return (secondsLeft - passed).clamp(0, secondsLeft);
  }

  /// What happened from this garage's point of view, for the history list.
  String get outcomeLabel {
    if (isAssigned && status == AssistanceStatus.completed) return 'Completed';
    return switch (offerStatus) {
      'rejected' => 'Rejected',
      'expired' => 'Missed',
      'withdrawn' => status == AssistanceStatus.cancelledByCustomer ? 'Customer cancelled' : 'Taken by another garage',
      'cancelled' => 'You cancelled',
      'accepted' => status.label,
      _ => status.label,
    };
  }
}

/// Live list for the garage app.
@immutable
class GarageInbox {
  const GarageInbox({required this.offers, required this.jobs});

  factory GarageInbox.fromJson(Object? json) {
    final j = Json.of(json);
    return GarageInbox(
      offers: j.objects('offers').map(GarageRequest.fromJson).toList(),
      jobs: j.objects('jobs').map(GarageRequest.fromJson).toList(),
    );
  }

  static const empty = GarageInbox(offers: [], jobs: []);

  final List<GarageRequest> offers;
  final List<GarageRequest> jobs;
}

/// A row of the admin assistance list (detail adds events, offers, cancellations).
@immutable
class AdminAssistRow {
  const AdminAssistRow({
    required this.id,
    required this.reference,
    required this.status,
    required this.breakdownType,
    required this.searchRadiusKm,
    required this.garagesNotified,
    required this.createdAt,
    required this.latitude,
    required this.longitude,
    this.vehicleType,
    this.vehicleMakeModel,
    this.addressText,
    this.customerName,
    this.customerPhone,
    this.garageId,
    this.garageName,
    this.acceptSeconds,
    this.etaMinutes,
    this.estimate,
    this.finalAmount,
    this.rating,
    this.closedAt,
    this.detail,
  });

  factory AdminAssistRow.fromJson(Object? json) {
    final j = Json.of(json);
    return AdminAssistRow(
      id: j.str('id'),
      reference: j.strOrNull('reference') ?? '',
      status: AssistanceStatus.parse(j.strOrNull('status')),
      breakdownType: BreakdownType.parse(j.strOrNull('breakdown_type')),
      vehicleType: AssistVehicleType.tryParse(j.strOrNull('vehicle_type')),
      vehicleMakeModel: j.strOrNull('vehicle_make_model'),
      addressText: j.strOrNull('address_text'),
      latitude: j.number('latitude', 0),
      longitude: j.number('longitude', 0),
      searchRadiusKm: j.integer('search_radius_km', 5),
      customerName: j.strOrNull('customer_name'),
      customerPhone: j.strOrNull('customer_phone'),
      garageId: j.strOrNull('garage_id'),
      garageName: j.strOrNull('garage_name'),
      garagesNotified: j.integer('garages_notified', 0),
      acceptSeconds: j.intOrNull('accept_seconds'),
      etaMinutes: j.intOrNull('eta_minutes'),
      estimate: j['estimate_amount_paise'] == null ? null : Money(j.integer('estimate_amount_paise')),
      finalAmount: j['final_amount_paise'] == null ? null : Money(j.integer('final_amount_paise')),
      rating: j.intOrNull('rating'),
      createdAt: j.dateTime('created_at'),
      closedAt: j.dateTimeOrNull('closed_at'),
      detail: j.map.containsKey('events') ? AdminAssistDetail.fromJson(j) : null,
    );
  }

  final String id;
  final String reference;
  final AssistanceStatus status;
  final BreakdownType breakdownType;
  final AssistVehicleType? vehicleType;
  final String? vehicleMakeModel;
  final String? addressText;
  final double latitude;
  final double longitude;
  final int searchRadiusKm;
  final String? customerName;
  final String? customerPhone;
  final String? garageId;
  final String? garageName;
  final int garagesNotified;
  final int? acceptSeconds;
  final int? etaMinutes;
  final Money? estimate;
  final Money? finalAmount;
  final int? rating;
  final DateTime createdAt;
  final DateTime? closedAt;
  final AdminAssistDetail? detail;
}

@immutable
class AdminAssistOffer {
  const AdminAssistOffer({
    required this.garageName,
    required this.round,
    required this.distanceKm,
    required this.status,
    required this.sentAt,
    this.respondedAt,
    this.rejectReason,
  });

  factory AdminAssistOffer.fromJson(Object? json) {
    final j = Json.of(json);
    return AdminAssistOffer(
      garageName: j.strOrNull('garage_name') ?? '',
      round: j.integer('round', 1),
      distanceKm: j.number('distance_km', 0),
      status: j.strOrNull('status') ?? '',
      sentAt: j.dateTime('sent_at'),
      respondedAt: j.dateTimeOrNull('responded_at'),
      rejectReason: j.strOrNull('reject_reason'),
    );
  }

  final String garageName;
  final int round;
  final double distanceKm;
  final String status;
  final DateTime sentAt;
  final DateTime? respondedAt;
  final String? rejectReason;
}

@immutable
class AdminAssistDetail {
  const AdminAssistDetail({
    required this.events,
    required this.offers,
    required this.cancellations,
    this.description,
    this.vehicleNumber,
    this.landmark,
    this.locationSource,
    this.estimateNote,
    this.estimateStatus,
    this.review,
  });

  factory AdminAssistDetail.fromJson(Json j) => AdminAssistDetail(
        description: j.strOrNull('description'),
        vehicleNumber: j.strOrNull('vehicle_number'),
        landmark: j.strOrNull('landmark'),
        locationSource: j.strOrNull('location_source'),
        estimateNote: j.strOrNull('estimate_note'),
        estimateStatus: j.strOrNull('estimate_status'),
        review: j['review'] == null ? null : AssistReview.fromJson(j['review']),
        events: j.objects('events').map(AssistEvent.fromJson).toList(),
        offers: j.objects('offers').map(AdminAssistOffer.fromJson).toList(),
        cancellations: j.objects('cancellations').map(AssistCancellation.fromJson).toList(),
      );

  final String? description;
  final String? vehicleNumber;
  final String? landmark;
  final String? locationSource;
  final String? estimateNote;
  final String? estimateStatus;
  final AssistReview? review;
  final List<AssistEvent> events;
  final List<AdminAssistOffer> offers;
  final List<AssistCancellation> cancellations;
}

@immutable
class AssistanceStats {
  const AssistanceStats({
    this.total = 0,
    this.open = 0,
    this.searching = 0,
    this.completed = 0,
    this.cancelledByCustomer = 0,
    this.cancelledByAdmin = 0,
    this.expired = 0,
    this.garageCancellations = 0,
    this.acceptedShare,
    this.avgAcceptSeconds,
    this.avgRating,
    this.garagesActive = 0,
    this.garagesOnline = 0,
    this.garagesPending = 0,
  });

  factory AssistanceStats.fromJson(Object? json) {
    final j = Json.of(json);
    return AssistanceStats(
      total: j.integer('total', 0),
      open: j.integer('open', 0),
      searching: j.integer('searching', 0),
      completed: j.integer('completed', 0),
      cancelledByCustomer: j.integer('cancelled_by_customer', 0),
      cancelledByAdmin: j.integer('cancelled_by_admin', 0),
      expired: j.integer('expired', 0),
      garageCancellations: j.integer('garage_cancellations', 0),
      acceptedShare: j['accepted_share'] == null ? null : j.number('accepted_share'),
      avgAcceptSeconds: j.intOrNull('avg_accept_seconds'),
      avgRating: j['avg_rating'] == null ? null : j.number('avg_rating'),
      garagesActive: j.integer('garages_active', 0),
      garagesOnline: j.integer('garages_online', 0),
      garagesPending: j.integer('garages_pending', 0),
    );
  }

  final int total;
  final int open;
  final int searching;
  final int completed;
  final int cancelledByCustomer;
  final int cancelledByAdmin;
  final int expired;
  final int garageCancellations;
  final double? acceptedShare;
  final int? avgAcceptSeconds;
  final double? avgRating;
  final int garagesActive;
  final int garagesOnline;
  final int garagesPending;
}
