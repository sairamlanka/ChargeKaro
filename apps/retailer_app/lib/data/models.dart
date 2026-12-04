import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_models/shared_models.dart';

/// Customer-facing projections returned by the retail RPCs
/// (supabase/migrations/20261022000100_retail_customer.sql). Parsing is
/// lenient: unknown values fall back instead of throwing.

@immutable
class HoursRange {
  const HoursRange(this.day, this.opens, this.closes);
  factory HoursRange.fromJson(Json j) => HoursRange(j.integer('day'), j.integer('opens'), j.integer('closes'));

  /// ISO weekday, 1 = Monday.
  final int day;
  final int opens;
  final int closes;
}

@immutable
class OpenState {
  const OpenState({required this.openNow, this.closesMinute, this.opensNextMinute});
  factory OpenState.fromJson(Json? j) => j == null
      ? const OpenState(openNow: false)
      : OpenState(openNow: j.boolean('open_now'), closesMinute: j.intOrNull('closes_minute'), opensNextMinute: j.intOrNull('opens_next_minute'));

  final bool openNow;
  final int? closesMinute;
  final int? opensNextMinute;
}

@immutable
class PointCounts {
  const PointCounts({required this.total, required this.available, required this.inUse, required this.unavailable, this.telemetry = false, this.updatedAt});
  factory PointCounts.fromJson(Json? j) => j == null
      ? const PointCounts(total: 0, available: 0, inUse: 0, unavailable: 0)
      : PointCounts(
          total: j.integer('total', 0),
          available: j.integer('available', 0),
          inUse: j.integer('in_use', 0),
          unavailable: j.integer('unavailable', 0),
          telemetry: j.strOrNull('status_source') == 'telemetry',
          updatedAt: j.dateTimeOrNull('status_updated_at'),
        );

  final int total;
  final int available;
  final int inUse;
  final int unavailable;

  /// False when statuses are typed in by station staff: they are then shown
  /// as "last reported", never as live.
  final bool telemetry;
  final DateTime? updatedAt;
}

@immutable
class NextSlot {
  const NextSlot(this.startAt, this.pointId, this.pointCode);
  static NextSlot? fromJson(Json? j) {
    if (j == null || j['start_at'] == null) return null;
    return NextSlot(j.dateTime('start_at'), j.str('charging_point_id'), j.strOrNull('charging_point_code') ?? '');
  }

  final DateTime startAt;
  final String pointId;
  final String pointCode;
}

/// Why a station cannot be booked. Null on a station means bookable.
enum UnavailableReason {
  temporarilyClosed('temporarily_closed'),
  notAcceptingBookings('not_accepting_bookings'),
  noBookablePoints('no_bookable_points'),
  unknown('unknown');

  const UnavailableReason(this.wire);
  final String wire;

  static UnavailableReason? parse(String? wire) {
    if (wire == null) return null;
    return values.firstWhere((v) => v.wire == wire, orElse: () => unknown);
  }
}

@immutable
class StationSummary {
  const StationSummary({
    required this.id,
    required this.name,
    required this.addressLine1,
    required this.city,
    required this.latitude,
    required this.longitude,
    required this.bookable,
    required this.points,
    required this.connectorTypes,
    required this.bookingFee,
    required this.open,
    this.operatorName,
    this.addressLine2,
    this.landmark,
    this.district,
    this.state,
    this.postalCode,
    this.distanceKm,
    this.offRouteKm,
    this.alongRouteKm,
    this.status = StationStatus.active,
    this.closedUntil,
    this.unavailableReason,
    this.amenities = const [],
    this.paymentMethods = const [],
    this.parkingSpaces = 0,
    this.isDemo = false,
    this.currentTypes = const [],
    this.vehicleTypes = const [],
    this.maxPowerKw,
    this.hours = const [],
    this.nextAvailable,
  });

  factory StationSummary.fromJson(Object? json) {
    final j = Json.of(json);
    return StationSummary(
      id: j.str('id'),
      name: j.str('name'),
      operatorName: j.strOrNull('operator_name'),
      addressLine1: j.strOrNull('address_line1') ?? '',
      addressLine2: j.strOrNull('address_line2'),
      landmark: j.strOrNull('landmark'),
      city: j.strOrNull('city') ?? '',
      district: j.strOrNull('district'),
      state: j.strOrNull('state'),
      postalCode: j.strOrNull('postal_code'),
      latitude: j.number('latitude', 0),
      longitude: j.number('longitude', 0),
      distanceKm: j['distance_km'] == null ? null : j.number('distance_km'),
      offRouteKm: j['off_route_km'] == null ? null : j.number('off_route_km'),
      alongRouteKm: j['along_route_km'] == null ? null : j.number('along_route_km'),
      status: StationStatus.parse(j.strOrNull('status')),
      closedUntil: j.dateTimeOrNull('closed_until'),
      bookable: j.boolean('bookable'),
      unavailableReason: UnavailableReason.parse(j.strOrNull('unavailable_reason')),
      amenities: [for (final a in j.strings('amenities')) ?Amenity.tryParse(a)],
      paymentMethods: [for (final m in j.strings('accepted_payment_methods')) ?StationPaymentMethod.tryParse(m)],
      parkingSpaces: j.integer('parking_spaces', 0),
      isDemo: j.boolean('is_demo'),
      points: PointCounts.fromJson(j.objectOrNull('points')),
      connectorTypes: j.strings('connector_types').map(ConnectorType.parse).toList(),
      currentTypes: j.strings('current_types').map(CurrentType.parse).toList(),
      vehicleTypes: [for (final v in j.strings('vehicle_types')) ?VehicleCategory.tryParse(v)],
      maxPowerKw: j['max_power_kw'] == null ? null : j.number('max_power_kw'),
      hours: j.objects('hours').map(HoursRange.fromJson).toList(),
      open: OpenState.fromJson(j.objectOrNull('open')),
      bookingFee: Money(j.integer('booking_fee_paise', 0)),
      nextAvailable: NextSlot.fromJson(j.objectOrNull('next_available')),
    );
  }

  final String id;
  final String name;
  final String? operatorName;
  final String addressLine1;
  final String? addressLine2;
  final String? landmark;
  final String city;
  final String? district;
  final String? state;
  final String? postalCode;
  final double latitude;
  final double longitude;

  /// Straight-line distance from the search centre. Never driving distance.
  final double? distanceKm;

  /// Set in a route search: how far the station is from the route line and
  /// how far along the route (from the start) it is, both in km.
  final double? offRouteKm;
  final double? alongRouteKm;
  final StationStatus status;
  final DateTime? closedUntil;
  final bool bookable;
  final UnavailableReason? unavailableReason;
  final List<Amenity> amenities;
  final List<StationPaymentMethod> paymentMethods;
  final int parkingSpaces;
  final bool isDemo;
  final PointCounts points;
  final List<ConnectorType> connectorTypes;
  final List<CurrentType> currentTypes;
  final List<VehicleCategory> vehicleTypes;
  final double? maxPowerKw;
  final List<HoursRange> hours;
  final OpenState open;
  final Money bookingFee;
  final NextSlot? nextAvailable;

  /// Whether the station will be open at [t], from its weekly hours (India
  /// time; the service covers India only). No hours listed means closed,
  /// the same rule the server uses for "open now".
  bool openAt(DateTime t) {
    if (status != StationStatus.active) return false;
    if (closedUntil != null && closedUntil!.isAfter(t)) return false;
    final local = t.toUtc().add(const Duration(hours: 5, minutes: 30));
    final minute = local.hour * 60 + local.minute;
    return hours.any((h) => h.day == local.weekday && h.opens <= minute && h.closes > minute);
  }

  String get shortAddress => [addressLine1, if (landmark != null && landmark!.isNotEmpty) landmark!, city].join(', ');
  String get fullAddress =>
      [addressLine1, ?addressLine2, ?landmark, city, if (postalCode != null) '${state ?? ''} $postalCode'.trim()].where((s) => s.isNotEmpty).join(', ');

  bool get is24x7 => hours.length == 7 && hours.every((h) => h.opens == 0 && h.closes == 1440);
}

@immutable
class ConnectorInfo {
  const ConnectorInfo(this.number, this.type, this.maxPowerKw, {this.advance = true});
  factory ConnectorInfo.fromJson(Json j) => ConnectorInfo(
        j.integer('number', 1),
        ConnectorType.parse(j.strOrNull('type')),
        j['max_power_kw'] == null ? null : j.number('max_power_kw'),
        // Servers before the advance-booking switch don't send it: bookable.
        advance: j['advance_booking'] == null || j.boolean('advance_booking'),
      );

  final int number;
  final ConnectorType type;
  final double? maxPowerKw;

  /// The owner opened this connector for advance booking. Without it the
  /// connector takes walk-ins only.
  final bool advance;
}

@immutable
class PointInfo {
  const PointInfo({
    required this.id,
    required this.code,
    required this.currentType,
    required this.maxPowerKw,
    required this.status,
    required this.bookable,
    required this.maxBookingMinutes,
    required this.connectors,
    this.name,
    this.vehicleTypes = const [],
    this.telemetry = false,
    this.statusUpdatedAt,
    this.unavailableReason,
    this.restrictionsNote,
    this.pricePerKwh,
  });

  factory PointInfo.fromJson(Json j) => PointInfo(
        id: j.str('id'),
        code: j.str('code'),
        name: j.strOrNull('name'),
        currentType: CurrentType.parse(j.strOrNull('current_type')),
        maxPowerKw: j.number('max_power_kw', 0),
        vehicleTypes: [for (final v in j.strings('vehicle_compatibility')) ?VehicleCategory.tryParse(v)],
        status: PointStatus.parse(j.strOrNull('operational_status')),
        telemetry: j.strOrNull('status_source') == 'telemetry',
        statusUpdatedAt: j.dateTimeOrNull('status_updated_at'),
        bookable: j.boolean('bookable'),
        unavailableReason: j.strOrNull('unavailable_reason'),
        restrictionsNote: j.strOrNull('restrictions_note'),
        maxBookingMinutes: j.integer('max_booking_minutes', 120),
        connectors: j.objects('connectors').map(ConnectorInfo.fromJson).toList(),
        pricePerKwh: j['price_per_kwh_paise'] == null ? null : Money(j.integer('price_per_kwh_paise', 0)),
      );

  final String id;
  final String code;
  final String? name;
  final CurrentType currentType;
  final double maxPowerKw;
  final List<VehicleCategory> vehicleTypes;
  final PointStatus status;
  final bool telemetry;
  final DateTime? statusUpdatedAt;
  final bool bookable;
  final String? unavailableReason;
  final String? restrictionsNote;
  final int maxBookingMinutes;
  final List<ConnectorInfo> connectors;

  /// Energy price at this point, paid at the station. Null = not published.
  final Money? pricePerKwh;

  String get label => name == null || name!.isEmpty ? code : '$code · $name';

  /// Has a connector open for advance booking.
  bool get takesAdvance => connectors.any((c) => c.advance);

  /// This point as advance booking sees it: only its advance connectors,
  /// and not bookable (reason `walk_in_only`) when it has none.
  PointInfo advanceOnly() {
    if (connectors.every((c) => c.advance)) return this;
    final kept = connectors.where((c) => c.advance).toList();
    return PointInfo(
      id: id,
      code: code,
      name: name,
      currentType: currentType,
      maxPowerKw: maxPowerKw,
      vehicleTypes: vehicleTypes,
      status: status,
      telemetry: telemetry,
      statusUpdatedAt: statusUpdatedAt,
      bookable: bookable && kept.isNotEmpty,
      unavailableReason: kept.isEmpty ? (unavailableReason ?? 'walk_in_only') : unavailableReason,
      restrictionsNote: restrictionsNote,
      maxBookingMinutes: maxBookingMinutes,
      connectors: kept,
      pricePerKwh: pricePerKwh,
    );
  }
}

@immutable
class SlotPolicy {
  const SlotPolicy({
    this.slotMinutes = 15,
    this.minBookingMinutes = 30,
    this.maxBookingMinutes = 120,
    this.minAdvanceMinutes = 15,
    this.maxAdvanceDays = 7,
    this.bufferMinutes = 0,
    this.arrivalGraceMinutes = 5,
    this.earlyCheckinMinutes = 15,
    this.reportBeforeMinutes = 5,
    this.cancelUntilMinutes = 0,
    this.autoNoShow = true,
  });

  factory SlotPolicy.fromJson(Json? j) => j == null
      ? const SlotPolicy()
      : SlotPolicy(
          slotMinutes: j.integer('slot_duration_minutes', 30),
          minBookingMinutes: j.integer('min_booking_minutes', 30),
          maxBookingMinutes: j.integer('max_booking_minutes', 120),
          minAdvanceMinutes: j.integer('min_advance_minutes', 15),
          maxAdvanceDays: j.integer('max_advance_days', 7),
          bufferMinutes: j.integer('buffer_minutes', 0),
          arrivalGraceMinutes: j.integer('arrival_grace_minutes', 5),
          earlyCheckinMinutes: j.integer('early_checkin_minutes', 15),
          reportBeforeMinutes: j.integer('report_before_minutes', 5),
          cancelUntilMinutes: j.integer('customer_cancel_until_minutes', 0),
          autoNoShow: j.boolean('auto_no_show_enabled', true),
        );

  final int slotMinutes;
  final int minBookingMinutes;
  final int maxBookingMinutes;
  final int minAdvanceMinutes;
  final int maxAdvanceDays;
  final int bufferMinutes;
  final int arrivalGraceMinutes;
  final int earlyCheckinMinutes;

  /// Customers are asked to be at the station this long before the start.
  final int reportBeforeMinutes;
  final int cancelUntilMinutes;
  final bool autoNoShow;
}

@immutable
class RefundPolicy {
  const RefundPolicy({
    required this.customerCancellationRefundable,
    required this.customerCutoffMinutes,
    required this.stationCancellationRefundable,
    required this.lateSlotLostRefundable,
    required this.confirmed,
  });

  factory RefundPolicy.fromJson(Json? j) => j == null
      ? const RefundPolicy(customerCancellationRefundable: false, customerCutoffMinutes: 0, stationCancellationRefundable: true, lateSlotLostRefundable: true, confirmed: false)
      : RefundPolicy(
          customerCancellationRefundable: j.boolean('customer_cancellation_refundable'),
          customerCutoffMinutes: j.integer('customer_cancellation_cutoff_minutes', 0),
          stationCancellationRefundable: j.boolean('business_cancellation_refundable', true),
          lateSlotLostRefundable: j.boolean('late_payment_slot_lost_refundable', true),
          confirmed: j.boolean('policy_confirmed'),
        );

  final bool customerCancellationRefundable;
  final int customerCutoffMinutes;
  final bool stationCancellationRefundable;
  final bool lateSlotLostRefundable;

  /// False while the platform owner has not confirmed the policy for production.
  final bool confirmed;
}

@immutable
class Closure {
  const Closure(this.startsAt, this.endsAt, this.kind);
  factory Closure.fromJson(Json j) => Closure(j.dateTime('starts_at'), j.dateTime('ends_at'), BlockedPeriodKind.parse(j.strOrNull('kind')));
  final DateTime startsAt;
  final DateTime endsAt;
  final BlockedPeriodKind kind;
}

@immutable
class StationDetail {
  const StationDetail({
    required this.summary,
    required this.isPublic,
    required this.points,
    required this.policy,
    required this.refundPolicy,
    required this.holdMinutes,
    this.description,
    this.contactPhone,
    this.closures = const [],
  });

  factory StationDetail.fromJson(Object? json) {
    final j = Json.of(json);
    final isPublic = j.boolean('public', true);
    return StationDetail(
      summary: isPublic
          ? StationSummary.fromJson(json)
          : StationSummary(
              id: j.str('id'),
              name: j.strOrNull('name') ?? '',
              addressLine1: '',
              city: '',
              latitude: 0,
              longitude: 0,
              bookable: false,
              unavailableReason: UnavailableReason.notAcceptingBookings,
              points: const PointCounts(total: 0, available: 0, inUse: 0, unavailable: 0),
              connectorTypes: const [],
              bookingFee: const Money.zero(),
              open: const OpenState(openNow: false),
            ),
      isPublic: isPublic,
      description: j.strOrNull('description'),
      contactPhone: j.strOrNull('contact_phone'),
      points: j.objects('points_detail').map(PointInfo.fromJson).toList(),
      policy: SlotPolicy.fromJson(j.objectOrNull('policy')),
      closures: j.objects('closures').map(Closure.fromJson).toList(),
      refundPolicy: RefundPolicy.fromJson(j.objectOrNull('refund_policy')),
      holdMinutes: j.integer('payment_hold_minutes', 10),
    );
  }

  final StationSummary summary;
  final bool isPublic;
  final String? description;
  final String? contactPhone;
  final List<PointInfo> points;
  final SlotPolicy policy;
  final List<Closure> closures;
  final RefundPolicy refundPolicy;
  final int holdMinutes;
}

enum SlotState {
  available,
  booked,
  reserved,
  blocked,
  closed,
  unavailable,
  past,
  tooSoon,
  tooFar;

  static SlotState parse(String? wire) => switch (wire) {
        'available' => available,
        'booked' => booked,
        'reserved' => reserved,
        'blocked' => blocked,
        'closed' => closed,
        'past' => past,
        'too_soon' => tooSoon,
        'too_far' => tooFar,
        _ => unavailable,
      };
}

@immutable
class SlotCell {
  const SlotCell(this.start, this.end, this.state, this.canStart);
  factory SlotCell.fromJson(Json j) =>
      SlotCell(j.dateTime('start_at'), j.dateTime('end_at'), SlotState.parse(j.strOrNull('state')), j.boolean('can_start'));

  final DateTime start;
  final DateTime end;
  final SlotState state;
  final bool canStart;
}

@immutable
class PointSlots {
  const PointSlots(this.point, this.cells);
  final PointInfo point;
  final List<SlotCell> cells;

  /// Whether [minutes] starting at [start] is free in this grid. The server
  /// re-checks; this only stops obviously invalid choices.
  bool fits(DateTime start, int minutes, int slotMinutes) {
    final i = cells.indexWhere((c) => c.start == start);
    if (i < 0 || !cells[i].canStart) return false;
    final needed = minutes ~/ slotMinutes;
    if (i + needed > cells.length) return false;
    for (var k = i; k < i + needed; k++) {
      if (cells[k].state != SlotState.available) return false;
      if (k > i && cells[k].start != cells[k - 1].end) return false;
    }
    return true;
  }
}

@immutable
class SlotGrid {
  const SlotGrid({
    required this.stationId,
    required this.date,
    required this.slotMinutes,
    required this.minBookingMinutes,
    required this.bufferMinutes,
    required this.bookingFee,
    required this.generatedAt,
    required this.points,
    this.unavailableReason,
  });

  factory SlotGrid.fromJson(Object? json) {
    final j = Json.of(json);
    return SlotGrid(
      stationId: j.str('station_id'),
      date: j.dateOrNull('date') ?? DateTime.now(),
      slotMinutes: j.integer('slot_minutes', 30),
      minBookingMinutes: j.integer('min_booking_minutes', 30),
      bufferMinutes: j.integer('buffer_minutes', 0),
      bookingFee: Money(j.integer('booking_fee_paise', 0)),
      generatedAt: j.dateTimeOrNull('generated_at') ?? DateTime.now().toUtc(),
      unavailableReason: UnavailableReason.parse(j.strOrNull('unavailable_reason')),
      // Slots are for booking ahead: only connectors open for it count.
      points: [for (final p in j.objects('points')) PointSlots(PointInfo.fromJson(p).advanceOnly(), p.objects('cells').map(SlotCell.fromJson).toList())],
    );
  }

  final String stationId;
  final DateTime date;
  final int slotMinutes;
  final int minBookingMinutes;
  final int bufferMinutes;
  final Money bookingFee;
  final DateTime generatedAt;
  final List<PointSlots> points;
  final UnavailableReason? unavailableReason;

  bool get hasAnyStart => points.any((p) => p.cells.any((c) => c.canStart));

  /// Points that have [connector] (wire value), or all points for null.
  List<PointSlots> pointsFor(String? connector) => connector == null
      ? points
      : points.where((p) => p.point.connectors.any((c) => c.type.wire == connector)).toList();

  /// Connector types offered by bookable points, for the connector picker.
  List<ConnectorType> get connectorTypes {
    final seen = <ConnectorType>{};
    for (final p in points.where((p) => p.point.bookable)) {
      for (final c in p.point.connectors) {
        seen.add(c.type);
      }
    }
    return seen.toList();
  }

  /// The station as one grid: for each start time, how many compatible
  /// points could take a booking of [minutes] starting then. The server
  /// assigns the actual point when the hold is made.
  List<StationCell> stationCells(int minutes, {String? connector}) {
    final eligible = pointsFor(connector);
    final bookable = eligible.where((p) => p.point.bookable).toList();
    final starts = <DateTime>{for (final p in eligible) for (final c in p.cells) c.start}.toList()..sort();
    return [
      for (final t in starts)
        () {
          final free = bookable.where((p) => p.fits(t, minutes, slotMinutes)).length;
          final states = [for (final p in eligible) ?p.cells.where((c) => c.start == t).firstOrNull?.state];
          // A point is free to start here, just not for this long (the next
          // booking, a block or closing time comes first): not "full".
          final tooLong = free == 0 &&
              bookable.any((p) => p.cells.any((c) => c.start == t && c.canStart && c.state == SlotState.available));
          return StationCell(t, free, bookable.length, free > 0 ? SlotState.available : _whyNone(states, bookable.isNotEmpty),
              tooLong: tooLong);
        }(),
    ];
  }

  static SlotState _whyNone(List<SlotState> states, bool anyBookable) {
    bool all(SlotState s) => states.isNotEmpty && states.every((x) => x == s);
    if (all(SlotState.past)) return SlotState.past;
    if (all(SlotState.closed)) return SlotState.closed;
    if (states.contains(SlotState.tooSoon)) return SlotState.tooSoon;
    if (states.contains(SlotState.tooFar)) return SlotState.tooFar;
    if (!anyBookable) return SlotState.unavailable;
    if (states.contains(SlotState.booked) || states.contains(SlotState.reserved)) return SlotState.booked;
    if (states.contains(SlotState.blocked)) return SlotState.blocked;
    // Free cells exist but the chosen length does not fit before the next
    // booking or closing time.
    if (states.contains(SlotState.available)) return SlotState.booked;
    return SlotState.unavailable;
  }
}

/// One start time at a station: [free] of [total] compatible points can take
/// the chosen length. [state] is available when [free] > 0, otherwise why not
/// (booked means every point is taken: the station is full).
@immutable
class StationCell {
  const StationCell(this.start, this.free, this.total, this.state, {this.tooLong = false});
  final DateTime start;
  final int free;
  final int total;
  final SlotState state;

  /// No point can take the chosen length from here, but a shorter one fits.
  final bool tooLong;

  bool get canBook => free > 0;
  bool get full => state == SlotState.booked && !tooLong;
}

@immutable
class SearchResult {
  const SearchResult({required this.inServiceArea, required this.radiusKm, required this.stations, required this.generatedAt, this.totalFound});
  factory SearchResult.fromJson(Object? json) {
    final j = Json.of(json);
    // One card per station, whatever the server sends.
    final seen = <String>{};
    final stations = [
      for (final s in (j['stations'] as List? ?? const []).map(StationSummary.fromJson))
        if (seen.add(s.id)) s,
    ];
    return SearchResult(
      inServiceArea: j.boolean('in_service_area', true),
      radiusKm: j['corridor_km'] != null ? j.number('corridor_km') : j.number('radius_km', 5),
      stations: stations,
      generatedAt: j.dateTimeOrNull('generated_at') ?? DateTime.now().toUtc(),
      totalFound: j.intOrNull('total_found'),
    );
  }

  final bool inServiceArea;

  /// Search radius, or for a route search the distance from the route.
  final double radiusKm;
  final List<StationSummary> stations;
  final DateTime generatedAt;

  /// Route search: every match before the server's limit was applied.
  final int? totalFound;

  bool get truncated => totalFound != null && totalFound! > stations.length;
}

@immutable
class AreaMatch {
  const AreaMatch({required this.label, required this.secondary, required this.latitude, required this.longitude, this.stationCount, this.fromProvider = false});
  factory AreaMatch.fromJson(Json j) => AreaMatch(
        label: j.strOrNull('label') ?? '',
        secondary: j.strOrNull('secondary') ?? '',
        latitude: j.number('latitude', 0),
        longitude: j.number('longitude', 0),
        stationCount: j.intOrNull('station_count'),
        fromProvider: j.strOrNull('source') == 'osm',
      );

  final String label;
  final String secondary;
  final double latitude;
  final double longitude;
  final int? stationCount;
  final bool fromProvider;

  Map<String, dynamic> toJson() => {
        'label': label,
        'secondary': secondary,
        'latitude': latitude,
        'longitude': longitude,
        if (stationCount != null) 'station_count': stationCount,
        if (fromProvider) 'source': 'osm',
      };
}

@immutable
class AreaSearchOutcome {
  const AreaSearchOutcome(this.matches, {required this.providerAvailable});
  final List<AreaMatch> matches;

  /// False when the map-provider search is not configured or failed; results
  /// then come only from localities that have stations.
  final bool providerAvailable;
}

/// Along My Route: a station within this distance (km) of the route line is
/// on the route; further away it needs a detour.
const onRouteKm = 0.5;

/// One end of a trip: a place the customer picked, or their device location.
@immutable
class TripPlace {
  const TripPlace({required this.label, required this.latitude, required this.longitude, this.fromDevice = false});
  factory TripPlace.fromArea(AreaMatch m) => TripPlace(label: m.label, latitude: m.latitude, longitude: m.longitude);
  factory TripPlace.fromJson(Map<String, dynamic> j) => TripPlace(
        label: j['label'] as String? ?? '',
        latitude: (j['lat'] as num).toDouble(),
        longitude: (j['lng'] as num).toDouble(),
        fromDevice: j['device'] as bool? ?? false,
      );

  final String label;
  final double latitude;
  final double longitude;
  final bool fromDevice;

  Map<String, dynamic> toJson() => {'label': label, 'lat': latitude, 'lng': longitude, 'device': fromDevice};

  @override
  bool operator ==(Object other) => other is TripPlace && other.label == label && other.latitude == latitude && other.longitude == longitude && other.fromDevice == fromDevice;
  @override
  int get hashCode => Object.hash(label, latitude, longitude, fromDevice);
}

/// A driving route from the route-plan function (OpenStreetMap routing).
@immutable
class RoutePlan {
  const RoutePlan({required this.distanceKm, required this.durationMinutes, required this.path});

  /// The engine's route first, then its alternatives (at most three in all).
  static List<RoutePlan> listFromJson(Object? json) {
    final j = Json.of(json);
    final routes = j['routes'];
    if (routes is List && routes.isNotEmpty) return routes.map(RoutePlan.fromJson).toList();
    return [RoutePlan.fromJson(json)];
  }

  factory RoutePlan.fromJson(Object? json) {
    final j = Json.of(json);
    return RoutePlan(
      distanceKm: j.number('distance_km', 0),
      durationMinutes: j.integer('duration_minutes', 0),
      path: [
        for (final p in j['path'] as List? ?? const [])
          if (p is List && p.length == 2) ((p[0] as num).toDouble(), (p[1] as num).toDouble()),
      ],
    );
  }

  final double distanceKm;
  final int durationMinutes;

  /// (lat, lng) points from start to destination, already simplified.
  final List<(double, double)> path;

  List<List<double>> get pathJson => [for (final (lat, lng) in path) [lat, lng]];

  /// Length of [path] in km, measured the way search_stations_along_route
  /// measures it. The simplified line cuts corners, so it is shorter than
  /// the road ([distanceKm]).
  double get lineKm {
    var sum = 0.0;
    for (var i = 1; i < path.length; i++) {
      final (lat1, lng1) = path[i - 1];
      final (lat2, lng2) = path[i];
      final dx = (lng2 - lng1) * 111.320 * math.cos(lat1 * math.pi / 180);
      final dy = (lat2 - lat1) * 110.574;
      sum += math.sqrt(dx * dx + dy * dy);
    }
    return sum;
  }

  /// Turns a distance along [path] (as the server reports "from start")
  /// into road km, so a station 120 km in by road says 120 km, not 112.
  double roadKmAlong(double lineAlongKm) {
    final line = lineKm;
    if (line <= 0 || distanceKm <= 0) return lineAlongKm;
    final k = (distanceKm / line).clamp(1.0, 1.6);
    return math.min(distanceKm, lineAlongKm * k);
  }
}

/// Driving distance and time by road (route-plan function).
@immutable
class DrivingDistance {
  const DrivingDistance({required this.distanceKm, required this.durationMinutes});
  static DrivingDistance? fromJson(Object? json) {
    if (json is! Map) return null;
    final j = Json.of(json);
    return DrivingDistance(distanceKm: j.number('distance_km', 0), durationMinutes: j.integer('duration_minutes', 0));
  }

  final double distanceKm;
  final int durationMinutes;
}

/// What a stop at a station adds to a trip: the route through the station
/// compared with the route without it.
@immutable
class Detour {
  const Detour({required this.extraKm, required this.extraMinutes});
  final double extraKm;
  final int extraMinutes;
}

@immutable
class AppStatus {
  const AppStatus({this.minBuild, this.maintenance = false, this.message});
  factory AppStatus.fromJson(Json? j) =>
      j == null ? const AppStatus() : AppStatus(minBuild: j.intOrNull('min_build'), maintenance: j.boolean('maintenance'), message: j.strOrNull('message'));
  final int? minBuild;
  final bool maintenance;
  final String? message;
}

@immutable
class BookingTerms {
  const BookingTerms({required this.fee, required this.holdMinutes, required this.refundPolicy, required this.termsVersion, this.appStatus = const AppStatus()});
  factory BookingTerms.fromJson(Object? json) {
    final j = Json.of(json);
    return BookingTerms(
      fee: Money(j.integer('booking_fee_paise', 0)),
      holdMinutes: j.integer('payment_hold_minutes', 10),
      refundPolicy: RefundPolicy.fromJson(j.objectOrNull('refund_policy')),
      termsVersion: j.strOrNull('terms_version') ?? 'unknown',
      appStatus: AppStatus.fromJson(j['app_status'] is Map ? j.objectOrNull('app_status') : null),
    );
  }

  final Money fee;
  final int holdMinutes;
  final RefundPolicy refundPolicy;
  final String termsVersion;
  final AppStatus appStatus;
}

@immutable
class SlotCheck {
  const SlotCheck({required this.available, required this.fee, this.reason, this.freePoints = 0, this.totalPoints = 0});
  factory SlotCheck.fromJson(Object? json) {
    final j = Json.of(json);
    return SlotCheck(
      available: j.boolean('available'),
      reason: j.strOrNull('reason'),
      fee: Money(j.integer('booking_fee_paise', 0)),
      freePoints: j.integer('free_points', 0),
      totalPoints: j.integer('total_points', 0),
    );
  }
  final bool available;
  final String? reason;
  final Money fee;
  final int freePoints;
  final int totalPoints;
}

// ---------------------------------------------------------------------------
// Customer bookings
// ---------------------------------------------------------------------------

@immutable
class PaymentInfo {
  const PaymentInfo({required this.status, this.reference, this.method, this.amount, this.capturedAt, this.failedAt, this.error});
  factory PaymentInfo.fromJson(Json j) => PaymentInfo(
        status: GatewayPaymentStatus.parse(j.strOrNull('status')),
        reference: j.strOrNull('reference'),
        method: j.strOrNull('method'),
        amount: j['amount_paise'] == null ? null : Money(j.integer('amount_paise')),
        capturedAt: j.dateTimeOrNull('captured_at'),
        failedAt: j.dateTimeOrNull('failed_at'),
        error: j.strOrNull('error'),
      );
  final GatewayPaymentStatus status;
  final String? reference;
  final String? method;
  final Money? amount;
  final DateTime? capturedAt;
  final DateTime? failedAt;
  final String? error;
}

@immutable
class RefundInfo {
  const RefundInfo({required this.status, required this.amount, required this.createdAt, this.reference, this.processedAt});
  factory RefundInfo.fromJson(Json j) => RefundInfo(
        status: RefundStatus.parse(j.strOrNull('status')),
        amount: Money(j.integer('amount_paise', 0)),
        reference: j.strOrNull('reference'),
        createdAt: j.dateTime('created_at'),
        processedAt: j.dateTimeOrNull('processed_at'),
      );
  final RefundStatus status;
  final Money amount;
  final String? reference;
  final DateTime createdAt;
  final DateTime? processedAt;
}

enum MessageDelivery { pending, sent, failed, skipped }

@immutable
class MessageInfo {
  const MessageInfo(this.channel, this.template, this.status, this.updatedAt);
  factory MessageInfo.fromJson(Json j) => MessageInfo(
        j.strOrNull('channel') ?? 'sms',
        j.strOrNull('template') ?? '',
        switch (j.strOrNull('status')) {
          'sent' => MessageDelivery.sent,
          'failed' => MessageDelivery.failed,
          'skipped' => MessageDelivery.skipped,
          _ => MessageDelivery.pending,
        },
        j.dateTimeOrNull('updated_at'),
      );
  final String channel;
  final String template;
  final MessageDelivery status;
  final DateTime? updatedAt;
}

@immutable
class TimelineEvent {
  const TimelineEvent(this.status, this.paymentStatus, this.actor, this.at);
  factory TimelineEvent.fromJson(Json j) => TimelineEvent(
        BookingStatus.parse(j.strOrNull('status')),
        BookingPaymentStatus.parse(j.strOrNull('payment_status')),
        ActorKind.parse(j.strOrNull('actor')),
        j.dateTime('at'),
      );
  final BookingStatus status;
  final BookingPaymentStatus paymentStatus;
  final ActorKind actor;
  final DateTime at;
}

/// What the customer should understand about a booking right now. Derived
/// only from server state; never from the app having returned from checkout.
enum CustomerPhase {
  pendingPayment,
  paymentProcessing,
  paymentFailed,
  confirmed,
  checkedIn,
  completed,
  cancelled,
  refundPending,
  refunded,
  expired,
  paidSlotLost,
  missed,
}

@immutable
class CustomerBooking {
  const CustomerBooking({
    required this.id,
    required this.reference,
    required this.stationId,
    required this.startAt,
    required this.endAt,
    required this.status,
    required this.paymentStatus,
    required this.fee,
    required this.stationName,
    required this.stationAddress,
    this.stationArea = '',
    required this.latitude,
    required this.longitude,
    required this.pointCode,
    required this.policy,
    this.holdExpiresAt,
    this.createdAt,
    this.confirmedAt,
    this.cancelledAt,
    this.cancellationActor,
    this.cancellationReason,
    this.refundEligible,
    this.checkedInAt,
    this.completedAt,
    this.noShowAt,
    this.stationPhone,
    this.stationStatus,
    this.pointName,
    this.pointPowerKw,
    this.connectors = const [],
    this.customerName,
    this.payment,
    this.hasOpenOrder = false,
    this.refunds = const [],
    this.messages = const [],
    this.events = const [],
    this.checkinOpensAt,
    this.checkinClosesAt,
    this.rescheduleCount = 0,
    this.canReschedule = false,
    this.originalStartAt,
    this.myRating,
    this.myReviewComment,
    this.bookedForOther = false,
    this.driverPhone,
    this.chargeAmount = const Money.zero(),
    this.chargeKwh,
    this.deliveredKwh,
  });

  factory CustomerBooking.fromJson(Object? json) {
    final j = Json.of(json);
    final s = j.objectOrNull('station') ?? Json(const {});
    final p = j.objectOrNull('point') ?? Json(const {});
    final addr = [s.strOrNull('address_line1'), s.strOrNull('address_line2'), s.strOrNull('landmark'), s.strOrNull('city'), s.strOrNull('postal_code')]
        .whereType<String>()
        .where((x) => x.isNotEmpty)
        .join(', ');
    return CustomerBooking(
      id: j.str('id'),
      reference: j.str('reference'),
      stationId: j.str('station_id'),
      startAt: j.dateTime('start_at'),
      endAt: j.dateTime('end_at'),
      status: BookingStatus.parse(j.strOrNull('status')),
      paymentStatus: BookingPaymentStatus.parse(j.strOrNull('payment_status')),
      fee: Money(j.integer('booking_fee_paise', 0)),
      holdExpiresAt: j.dateTimeOrNull('hold_expires_at'),
      createdAt: j.dateTimeOrNull('created_at'),
      confirmedAt: j.dateTimeOrNull('confirmed_at'),
      cancelledAt: j.dateTimeOrNull('cancelled_at'),
      cancellationActor: j['cancellation_actor'] == null ? null : ActorKind.parse(j.strOrNull('cancellation_actor')),
      cancellationReason: j.strOrNull('cancellation_reason'),
      refundEligible: j.boolOrNull('refund_eligible'),
      checkedInAt: j.dateTimeOrNull('checked_in_at'),
      completedAt: j.dateTimeOrNull('completed_at'),
      noShowAt: j.dateTimeOrNull('no_show_at'),
      customerName: j.strOrNull('customer_display_name'),
      stationName: s.strOrNull('name') ?? '',
      stationAddress: addr,
      stationArea: [s.strOrNull('address_line1'), s.strOrNull('city')].whereType<String>().where((x) => x.isNotEmpty).join(', '),
      latitude: s.number('latitude', 0),
      longitude: s.number('longitude', 0),
      stationPhone: s.strOrNull('contact_phone'),
      stationStatus: s['status'] == null ? null : StationStatus.parse(s.strOrNull('status')),
      pointCode: p.strOrNull('code') ?? '',
      pointName: p.strOrNull('name'),
      pointPowerKw: p['max_power_kw'] == null ? null : p.number('max_power_kw'),
      connectors: p.strings('connectors').map(ConnectorType.parse).toList(),
      policy: SlotPolicy.fromJson(j.objectOrNull('policy')),
      payment: j['payment'] is Map ? PaymentInfo.fromJson(j.objectOrNull('payment')!) : null,
      hasOpenOrder: j.boolean('has_open_order'),
      refunds: j.objects('refunds').map(RefundInfo.fromJson).toList(),
      messages: j.objects('messages').map(MessageInfo.fromJson).toList(),
      events: j.objects('events').map(TimelineEvent.fromJson).toList(),
      checkinOpensAt: j.dateTimeOrNull('checkin_opens_at'),
      checkinClosesAt: j.dateTimeOrNull('checkin_closes_at'),
      rescheduleCount: j.integer('reschedule_count', 0),
      canReschedule: j.boolean('can_reschedule'),
      originalStartAt: j.dateTimeOrNull('original_start_at'),
      myRating: j.intOrNull('my_rating'),
      myReviewComment: j.strOrNull('my_review_comment'),
      bookedForOther: j.boolean('booked_for_other'),
      driverPhone: j.strOrNull('driver_phone'),
      chargeAmount: Money(j.integer('charge_amount_paise', 0)),
      chargeKwh: j['charge_kwh'] == null ? null : j.number('charge_kwh'),
      deliveredKwh: j['delivered_kwh'] == null ? null : j.number('delivered_kwh'),
    );
  }

  /// Prepaid walk-in: the charging bill paid with the booking fee, its
  /// units, and the units the station reported at the end (unused units
  /// are refunded automatically).
  final Money chargeAmount;
  final double? chargeKwh;
  final double? deliveredKwh;

  /// Charging is paid in the app, before the station starts it.
  bool get prepaid => chargeAmount.paise > 0;

  /// What the customer pays: booking fee plus any charging bill.
  Money get total => fee + chargeAmount;

  /// Reschedule: how often it was moved, whether it can move now (server
  /// rule: once, before the cancellation cut-off) and its first start time.
  final int rescheduleCount;
  final bool canReschedule;
  final DateTime? originalStartAt;

  /// The customer's own station rating for this booking (1-5), if given.
  final int? myRating;
  final String? myReviewComment;

  /// Someone else is charging: [customerName] is then the driver's name.
  final bool bookedForOther;
  final String? driverPhone;

  /// Arrival window as the server computes it (falls back to the policy for
  /// older responses).
  final DateTime? checkinOpensAt;
  final DateTime? checkinClosesAt;

  final String id;
  final String reference;
  final String stationId;
  final DateTime startAt;
  final DateTime endAt;
  final BookingStatus status;
  final BookingPaymentStatus paymentStatus;
  final Money fee;
  final DateTime? holdExpiresAt;
  final DateTime? createdAt;
  final DateTime? confirmedAt;
  final DateTime? cancelledAt;
  final ActorKind? cancellationActor;
  final String? cancellationReason;
  final bool? refundEligible;
  final DateTime? checkedInAt;
  final DateTime? completedAt;
  final DateTime? noShowAt;
  final String? customerName;
  final String stationName;
  final String stationAddress;

  /// Short location for compact cards, e.g. "Hafeezpet, Hyderabad".
  final String stationArea;
  final double latitude;
  final double longitude;
  final String? stationPhone;
  final StationStatus? stationStatus;
  final String pointCode;
  final String? pointName;
  final double? pointPowerKw;
  final List<ConnectorType> connectors;
  final SlotPolicy policy;
  final PaymentInfo? payment;
  final bool hasOpenOrder;
  final List<RefundInfo> refunds;
  final List<MessageInfo> messages;
  final List<TimelineEvent> events;

  Duration get duration => endAt.difference(startAt);

  CustomerPhase phaseAt(DateTime now) {
    switch (status) {
      case BookingStatus.paymentPending:
        if (payment?.status == GatewayPaymentStatus.authorized) return CustomerPhase.paymentProcessing;
        if (paymentStatus == BookingPaymentStatus.failed) return CustomerPhase.paymentFailed;
        return CustomerPhase.pendingPayment;
      case BookingStatus.confirmed:
        return CustomerPhase.confirmed;
      case BookingStatus.arrived:
      case BookingStatus.inProgress:
        return CustomerPhase.checkedIn;
      case BookingStatus.completed:
        return CustomerPhase.completed;
      case BookingStatus.noShow:
        return CustomerPhase.missed;
      case BookingStatus.cancelled:
      case BookingStatus.expired:
        if (paymentStatus == BookingPaymentStatus.refundPending || refunds.any((r) => r.status != RefundStatus.processed)) {
          return CustomerPhase.refundPending;
        }
        if (paymentStatus == BookingPaymentStatus.refunded) return CustomerPhase.refunded;
        if (paymentStatus == BookingPaymentStatus.paid) {
          // Paid but no longer holding a slot: either kept under the policy
          // (customer cancellation) or a late payment after the hold ended.
          return status == BookingStatus.expired || cancellationActor == null ? CustomerPhase.paidSlotLost : CustomerPhase.cancelled;
        }
        return status == BookingStatus.expired ? CustomerPhase.expired : CustomerPhase.cancelled;
    }
  }

  bool isUpcomingAt(DateTime now) => endAt.isAfter(now) && (status == BookingStatus.confirmed || status == BookingStatus.paymentPending);

  /// Check-in opens [start − early]; the point is held until [start + grace].
  DateTime get arrivalOpensAt => checkinOpensAt ?? startAt.subtract(Duration(minutes: policy.earlyCheckinMinutes));
  DateTime get arrivalClosesAt => checkinClosesAt ?? startAt.add(Duration(minutes: policy.arrivalGraceMinutes));

  /// When the customer is asked to be at the station.
  DateTime get reportBy => startAt.subtract(Duration(minutes: policy.reportBeforeMinutes));
}

@immutable
class CancellationPreview {
  const CancellationPreview({
    required this.allowed,
    required this.refundEligible,
    required this.refundAmount,
    required this.policyConfirmed,
    this.reason,
    this.paymentInProgress = false,
    this.cancelUntil,
    this.refundUntil,
  });

  factory CancellationPreview.fromJson(Object? json) {
    final j = Json.of(json);
    return CancellationPreview(
      allowed: j.boolean('allowed'),
      reason: j.strOrNull('reason'),
      refundEligible: j.boolean('refund_eligible'),
      refundAmount: Money(j.integer('refund_amount_paise', 0)),
      policyConfirmed: j.boolean('policy_confirmed'),
      paymentInProgress: j.boolean('payment_in_progress'),
      cancelUntil: j.dateTimeOrNull('cancel_until'),
      refundUntil: j.dateTimeOrNull('refund_until'),
    );
  }

  final bool allowed;
  final String? reason;
  final bool refundEligible;
  final Money refundAmount;
  final bool policyConfirmed;
  final bool paymentInProgress;
  final DateTime? cancelUntil;
  final DateTime? refundUntil;
}

@immutable
class OrderInfo {
  const OrderInfo({required this.orderId, required this.keyId, required this.amount, required this.bookingId, this.holdExpiresAt});
  factory OrderInfo.fromJson(Object? json) {
    final j = Json.of(json);
    return OrderInfo(
      orderId: j.str('order_id'),
      keyId: j.str('key_id'),
      amount: Money(j.integer('amount_paise')),
      bookingId: j.str('booking_id'),
      holdExpiresAt: j.dateTimeOrNull('hold_expires_at'),
    );
  }
  final String orderId;
  final String keyId;
  final Money amount;
  final String bookingId;
  final DateTime? holdExpiresAt;
}

@immutable
class CustomerProfile {
  const CustomerProfile(
      {required this.id, this.fullName, this.phone, this.email, this.receiptEmail, this.prefs = const {}, this.locale, this.whatsappOptIn = false, this.emailVerified = false});
  factory CustomerProfile.fromJson(Object? json) {
    final j = Json.of(json);
    final prefs = j['notification_prefs'];
    return CustomerProfile(
      id: j.str('id'),
      fullName: j.strOrNull('full_name'),
      phone: j.strOrNull('phone'),
      email: j.strOrNull('email'),
      receiptEmail: j.strOrNull('receipt_email'),
      prefs: prefs is Map ? prefs.map((k, v) => MapEntry(k.toString(), v == true)) : const {},
      locale: j.strOrNull('locale'),
      whatsappOptIn: j['whatsapp_opt_in'] == true,
      emailVerified: j['email_verified_at'] != null,
    );
  }
  final String id;
  final String? fullName;
  final String? phone;
  final String? email;
  final String? receiptEmail;
  final Map<String, bool> prefs;
  final String? locale;

  /// Agreed to WhatsApp messages: sign-in codes and booking updates go by
  /// WhatsApp first, SMS second. Otherwise SMS only.
  final bool whatsappOptIn;

  /// The contact email was confirmed with a code. Booking emails go only to a
  /// verified address.
  final bool emailVerified;

  String? get contactEmail => receiptEmail ?? email;
  bool pref(String key) => prefs[key] ?? true;
}

@immutable
class DeletionCheck {
  const DeletionCheck({required this.activeBookings, required this.pendingRefunds, required this.hasRole, this.pendingRequestAt});
  factory DeletionCheck.fromJson(Object? json) {
    final j = Json.of(json);
    final req = j['pending_request'];
    return DeletionCheck(
      activeBookings: j.integer('active_bookings', 0),
      pendingRefunds: j.integer('pending_refunds', 0),
      hasRole: j.boolean('is_business_member') || j.boolean('is_platform_staff'),
      pendingRequestAt: req is Map ? Json.of(req).dateTimeOrNull('created_at') : null,
    );
  }
  final int activeBookings;
  final int pendingRefunds;
  final bool hasRole;
  final DateTime? pendingRequestAt;

  bool get blocked => activeBookings > 0 || pendingRefunds > 0 || hasRole;
}

/// Masks a phone for display: +91 98•••••210.
String maskPhone(String? phone) {
  if (phone == null || phone.length < 6) return phone ?? '';
  final p = phone.startsWith('+91') && phone.length == 13 ? phone.substring(3) : phone;
  final prefix = phone.startsWith('+91') && phone.length == 13 ? '+91 ' : '';
  return '$prefix${p.substring(0, 2)}${'•' * (p.length - 5)}${p.substring(p.length - 3)}';
}

/// Masks an email for display: ra•••@example.com.
String maskEmail(String? email) {
  if (email == null || !email.contains('@')) return email ?? '';
  final at = email.indexOf('@');
  final name = email.substring(0, at);
  final shown = name.length <= 2 ? name.substring(0, 1) : name.substring(0, 2);
  return '$shown•••${email.substring(at)}';
}

/// A check-in QR issued by the server. Only the latest one works: asking
/// for a new one revokes the previous code. The payload holds an opaque
/// random token, nothing about the customer or payment.
@immutable
class BookingQr {
  const BookingQr({required this.bookingId, required this.payload, required this.expiresAt, this.issuedAt});

  factory BookingQr.fromJson(String bookingId, Object? json) {
    final j = Json.of(json);
    return BookingQr(
      bookingId: bookingId,
      payload: j.str('qr_payload'),
      expiresAt: j.dateTime('expires_at'),
      issuedAt: j.dateTimeOrNull('issued_at'),
    );
  }

  final String bookingId;
  final String payload;
  final DateTime expiresAt;
  final DateTime? issuedAt;

  bool expiredAt(DateTime now) => !now.isBefore(expiresAt);

  Map<String, dynamic> toJson() => {
        'qr_payload': payload,
        'expires_at': expiresAt.toUtc().toIso8601String(),
        'issued_at': issuedAt?.toUtc().toIso8601String(),
      };
}

/// Ratings shown on the station page.
@immutable
class StationReviews {
  const StationReviews({this.average, this.count = 0, this.stars = const {}, this.recent = const []});
  factory StationReviews.fromJson(Object? json) {
    final j = Json.of(json);
    final stars = j.objectOrNull('stars');
    return StationReviews(
      average: j['average'] == null ? null : j.number('average'),
      count: j.integer('count', 0),
      stars: {for (var i = 1; i <= 5; i++) i: stars?.integer('$i', 0) ?? 0},
      recent: j.objects('recent').map(StationReview.fromJson).toList(),
    );
  }
  final double? average;
  final int count;
  final Map<int, int> stars;
  final List<StationReview> recent;
}

@immutable
class StationReview {
  const StationReview({required this.rating, required this.name, required this.createdAt, this.comment});
  factory StationReview.fromJson(Json j) =>
      StationReview(rating: j.integer('rating', 0), name: j.strOrNull('name') ?? '', comment: j.strOrNull('comment'), createdAt: j.dateTime('created_at'));
  final int rating;
  final String name;
  final String? comment;
  final DateTime createdAt;
}

/// How the customer says how much charge they need in the station popup.
enum ChargeGoal { percent, units, amount }

/// The charging cost estimated when the slot was chosen (paid at the
/// station, not to ChargeKaro), kept on the device to show after payment.
@immutable
class ChargeCostEstimate {
  const ChargeCostEstimate({required this.low, required this.high, required this.units});

  factory ChargeCostEstimate.fromJson(Map<String, dynamic> j) =>
      ChargeCostEstimate(low: Money((j['low'] as num).toInt()), high: Money((j['high'] as num).toInt()), units: (j['units'] as num).toDouble());

  final Money low;
  final Money high;

  /// Units (kWh at the charger) the estimate is for.
  final double units;

  Map<String, dynamic> toJson() => {'low': low.paise, 'high': high.paise, 'units': units};
}

/// The customer's car, for charge estimates. Kept on the device.
@immutable
class VehicleProfile {
  const VehicleProfile({
    required this.batteryKwh,
    this.fromPercent = 20,
    this.toPercent = 80,
    this.rangeKm,
    this.modelId,
    this.name,
    this.acKw,
    this.dcKw,
    this.dcAvgKw,
    this.connector,
    this.goal = ChargeGoal.percent,
    this.units,
    this.amountRupees,
  });

  /// The customer's car picked from ChargeKaro's list.
  factory VehicleProfile.ofModel(EvModel m, {int fromPercent = 20, int toPercent = 80, double? rangeKm}) => VehicleProfile(
        batteryKwh: m.batteryKwh,
        fromPercent: fromPercent,
        toPercent: toPercent,
        rangeKm: rangeKm,
        modelId: m.id,
        name: m.name,
        acKw: m.acKw,
        dcKw: m.dcKw,
        dcAvgKw: m.dcAvgKw,
        connector: m.connector,
      );

  factory VehicleProfile.fromJson(Map<String, dynamic> j) => VehicleProfile(
        batteryKwh: (j['kwh'] as num).toDouble(),
        fromPercent: (j['from'] as num?)?.toInt() ?? 20,
        toPercent: (j['to'] as num?)?.toInt() ?? 80,
        rangeKm: (j['range_km'] as num?)?.toDouble(),
        modelId: j['model_id'] as String?,
        name: j['name'] as String?,
        acKw: (j['ac_kw'] as num?)?.toDouble(),
        dcKw: (j['dc_kw'] as num?)?.toDouble(),
        dcAvgKw: (j['dc_avg_kw'] as num?)?.toDouble(),
        connector: j['connector'] as String?,
        goal: ChargeGoal.values.where((g) => g.name == j['goal']).firstOrNull ?? ChargeGoal.percent,
        units: (j['units'] as num?)?.toDouble(),
        amountRupees: (j['amount'] as num?)?.toInt(),
      );
  final double batteryKwh;
  final int fromPercent;
  final int toPercent;

  /// Distance on a full battery, as the driver knows it. Null until set.
  final double? rangeKm;

  /// The car in ChargeKaro's list, or null for a car entered by hand.
  final String? modelId;

  /// "Tata Nexon.ev 45 kWh", or the name typed for a car not in the list.
  final String? name;

  /// Fastest AC charging the car takes. Null: not known.
  final double? acKw;

  /// Peak DC power; null when the car can't fast charge (for a listed
  /// car) or it isn't known (for a car entered by hand).
  final double? dcKw;

  /// Average DC power over a 20 -> 80% fast charge. Null: not known.
  final double? dcAvgKw;
  final String? connector;

  /// How the customer last said how much charge they need: a battery %,
  /// a number of units ([units], kWh at the charger) or an amount
  /// ([amountRupees]).
  final ChargeGoal goal;
  final double? units;
  final int? amountRupees;

  Map<String, dynamic> toJson() => {
        'kwh': batteryKwh,
        'from': fromPercent,
        'to': toPercent,
        'range_km': ?rangeKm,
        'model_id': ?modelId,
        'name': ?name,
        'ac_kw': ?acKw,
        'dc_kw': ?dcKw,
        'dc_avg_kw': ?dcAvgKw,
        'connector': ?connector,
        if (goal != ChargeGoal.percent) 'goal': goal.name,
        'units': ?units,
        'amount': ?amountRupees,
      };

  /// A listed car without DC power charges on AC only.
  bool get acOnly => modelId != null && dcKw == null;

  /// Charging speeds come from typical values, not the car's own.
  bool get approximate => acKw == null || (!acOnly && dcAvgKw == null && dcKw == null);

  /// [rangeKm], or a rough guess from the battery size: small packs are
  /// two- and three-wheelers (about 30 km per kWh), bigger ones cars (about 6.5).
  double get fullRangeKm => rangeKm ?? (batteryKwh < 10 ? batteryKwh * 30 : batteryKwh * 6.5);

  VehicleProfile copyWith({
    double? batteryKwh,
    int? fromPercent,
    int? toPercent,
    double? rangeKm,
    ChargeGoal? goal,
    double? units,
    int? amountRupees,
  }) =>
      VehicleProfile(
        batteryKwh: batteryKwh ?? this.batteryKwh,
        fromPercent: fromPercent ?? this.fromPercent,
        toPercent: toPercent ?? this.toPercent,
        rangeKm: rangeKm ?? this.rangeKm,
        modelId: modelId,
        name: name,
        acKw: acKw,
        dcKw: dcKw,
        dcAvgKw: dcAvgKw,
        connector: connector,
        goal: goal ?? this.goal,
        units: units ?? this.units,
        amountRupees: amountRupees ?? this.amountRupees,
      );

  double get neededKwh => batteryKwh * (toPercent - fromPercent).clamp(0, 100) / 100;
}

/// Rough charge estimate: energy needed, time at the charger's power (with
/// a 15% loss/taper allowance, never above the slot's length), and cost at
/// the station's published price range.
@immutable
class ChargeEstimate {
  const ChargeEstimate({required this.energyKwh, required this.fullMinutes, required this.powerKw, this.slotKwh, this.lowCost, this.highCost, this.lowPrice});

  static const efficiency = 0.85;

  factory ChargeEstimate.of(VehicleProfile v, {required double powerKw, int? slotMinutes, List<Money> prices = const []}) {
    final energy = v.neededKwh;
    final effective = powerKw * efficiency;
    final minutes = effective <= 0 ? 0 : (energy / effective * 60).ceil();
    final slotKwh = slotMinutes == null ? null : effective * slotMinutes / 60;
    final billed = slotKwh == null ? energy : (slotKwh < energy ? slotKwh : energy);
    Money? cost(Money p) => Money((p.paise * billed).round());
    final sorted = [...prices]..sort((a, b) => a.paise.compareTo(b.paise));
    return ChargeEstimate(
      energyKwh: energy,
      fullMinutes: minutes,
      powerKw: powerKw,
      slotKwh: slotKwh,
      lowCost: sorted.isEmpty ? null : cost(sorted.first),
      highCost: sorted.isEmpty ? null : cost(sorted.last),
      lowPrice: sorted.isEmpty ? null : sorted.first,
    );
  }

  final double energyKwh;
  final int fullMinutes;
  final double powerKw;

  /// Energy the chosen slot length can deliver, if a length is chosen.
  final double? slotKwh;
  final Money? lowCost;
  final Money? highCost;
  final Money? lowPrice;

  bool get slotTooShort => slotKwh != null && slotKwh! + 0.05 < energyKwh;
}

/// A wait for a free time at a full station.
@immutable
class WaitlistEntry {
  const WaitlistEntry({
    required this.id,
    required this.stationId,
    required this.stationName,
    required this.windowStart,
    required this.windowEnd,
    required this.minutes,
    this.notifiedAt,
    this.notifiedStart,
  });
  factory WaitlistEntry.fromJson(Json j) => WaitlistEntry(
        id: j.str('id'),
        stationId: j.str('station_id'),
        stationName: j.strOrNull('station_name') ?? '',
        windowStart: j.dateTime('window_start'),
        windowEnd: j.dateTime('window_end'),
        minutes: j.integer('minutes', 30),
        notifiedAt: j.dateTimeOrNull('notified_at'),
        notifiedStart: j.dateTimeOrNull('notified_start'),
      );
  final String id;
  final String stationId;
  final String stationName;
  final DateTime windowStart;
  final DateTime windowEnd;
  final int minutes;

  /// Set when a booking was cancelled and a time in the window became free.
  final DateTime? notifiedAt;
  final DateTime? notifiedStart;
}


/// A station pin on the Map tab (public fields only).
@immutable
class MapStation {
  const MapStation({required this.id, required this.name, required this.latitude, required this.longitude, this.city, this.address, this.isDemo = false, this.open = true});

  factory MapStation.fromJson(Object? json) {
    final j = Json.of(json);
    return MapStation(
      id: j.str('id'),
      name: j.strOrNull('name') ?? '',
      latitude: j.number('latitude', 0),
      longitude: j.number('longitude', 0),
      city: j.strOrNull('city'),
      address: j.strOrNull('address_line1'),
      isDemo: j['is_demo'] == true,
      open: j.strOrNull('status') != 'temporarily_closed',
    );
  }

  final String id;
  final String name;
  final double latitude;
  final double longitude;
  final String? city;
  final String? address;
  final bool isDemo;
  final bool open;

  String get subtitle => [if (address != null && address!.isNotEmpty) address!, if (city != null && city!.isNotEmpty) city!].join(', ');
}
