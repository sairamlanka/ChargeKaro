import 'package:meta/meta.dart';

import 'json.dart';
import 'money.dart';

/// Account status of a franchise company (brand).
enum CompanyStatus {
  pendingVerification('pending_verification', 'Waiting for approval'),
  active('active', 'Active'),
  suspended('suspended', 'Suspended'),
  deactivated('deactivated', 'Deactivated');

  const CompanyStatus(this.wire, this.label);
  final String wire;
  final String label;

  static CompanyStatus parse(String? wire) =>
      values.firstWhere((v) => v.wire == wire, orElse: () => CompanyStatus.pendingVerification);
}

/// A franchisor brand (e.g. "GoEV") whose franchises are station businesses.
@immutable
class Company {
  const Company({
    required this.id,
    required this.brandName,
    required this.legalName,
    required this.ownerFullName,
    required this.contactPhone,
    required this.contactEmail,
    required this.status,
    this.gstin,
    this.website,
    this.city,
    this.state,
    this.statusReason,
    this.createdAt,
    this.franchiseCount = 0,
    this.stationCount = 0,
    this.pendingRequests = 0,
    this.ownerName,
    this.ownerEmail,
    this.ownerPhone,
  });

  factory Company.fromJson(Object? json) {
    final j = Json.of(json);
    final owner = j.objectOrNull('owner');
    return Company(
      id: j.str('id'),
      brandName: j.str('brand_name'),
      legalName: j.str('legal_name'),
      ownerFullName: j.str('owner_full_name'),
      contactPhone: j.str('contact_phone'),
      contactEmail: j.str('contact_email'),
      status: CompanyStatus.parse(j.strOrNull('status')),
      gstin: j.strOrNull('gstin'),
      website: j.strOrNull('website'),
      city: j.strOrNull('city'),
      state: j.strOrNull('state'),
      statusReason: j.strOrNull('status_reason'),
      createdAt: j.dateTimeOrNull('created_at'),
      franchiseCount: j.integer('franchise_count', 0),
      stationCount: j.integer('station_count', 0),
      pendingRequests: j.integer('pending_requests', 0),
      ownerName: owner?.strOrNull('full_name'),
      ownerEmail: owner?.strOrNull('email'),
      ownerPhone: owner?.strOrNull('phone'),
    );
  }

  final String id;
  final String brandName;
  final String legalName;
  final String ownerFullName;
  final String contactPhone;
  final String contactEmail;
  final CompanyStatus status;
  final String? gstin;
  final String? website;
  final String? city;
  final String? state;
  final String? statusReason;
  final DateTime? createdAt;
  final int franchiseCount;
  final int stationCount;
  final int pendingRequests;

  /// The login that owns the company (admin view only).
  final String? ownerName;
  final String? ownerEmail;
  final String? ownerPhone;

  bool get isActive => status == CompanyStatus.active;
}

@immutable
class FranchiseStation {
  const FranchiseStation({required this.id, required this.name, required this.city, required this.state, required this.status});

  factory FranchiseStation.fromJson(Object? json) {
    final j = Json.of(json);
    return FranchiseStation(
      id: j.str('station_id'),
      name: j.str('name'),
      city: j.strOrNull('city') ?? '',
      state: j.strOrNull('state') ?? '',
      status: j.strOrNull('status') ?? '',
    );
  }

  final String id;
  final String name;
  final String city;
  final String state;
  final String status;
}

/// A station business that is part of a company.
@immutable
class Franchise {
  const Franchise({
    required this.businessId,
    required this.name,
    required this.ownerName,
    required this.contactPhone,
    required this.contactEmail,
    required this.businessStatus,
    this.city,
    this.state,
    this.linkedAt,
    this.stations = const [],
  });

  factory Franchise.fromJson(Object? json) {
    final j = Json.of(json);
    return Franchise(
      businessId: j.str('business_id'),
      name: j.str('business_name'),
      ownerName: j.strOrNull('owner_full_name') ?? '',
      contactPhone: j.strOrNull('contact_phone') ?? '',
      contactEmail: j.strOrNull('contact_email') ?? '',
      businessStatus: j.strOrNull('business_status') ?? '',
      city: j.strOrNull('city'),
      state: j.strOrNull('state'),
      linkedAt: j.dateTimeOrNull('linked_at'),
      stations: j['stations'] is List ? j.objects('stations').map((s) => FranchiseStation.fromJson(s.map)).toList() : const [],
    );
  }

  final String businessId;
  final String name;
  final String ownerName;
  final String contactPhone;
  final String contactEmail;
  final String businessStatus;
  final String? city;
  final String? state;
  final DateTime? linkedAt;
  final List<FranchiseStation> stations;
}

/// A request the company sent to a franchise owner's email.
@immutable
class CompanyLinkRequest {
  const CompanyLinkRequest({
    required this.id,
    required this.invitedEmail,
    required this.status,
    required this.createdAt,
    this.message,
    this.businessName,
    this.decidedAt,
  });

  factory CompanyLinkRequest.fromJson(Object? json) {
    final j = Json.of(json);
    return CompanyLinkRequest(
      id: j.str('id'),
      invitedEmail: j.str('invited_email'),
      status: j.str('status'),
      createdAt: j.dateTime('created_at'),
      message: j.strOrNull('message'),
      businessName: j.strOrNull('business_name'),
      decidedAt: j.dateTimeOrNull('decided_at'),
    );
  }

  final String id;
  final String invitedEmail;

  /// pending, accepted, declined or cancelled.
  final String status;
  final DateTime createdAt;
  final String? message;
  final String? businessName;
  final DateTime? decidedAt;

  bool get isPending => status == 'pending';
}

/// What a franchise owner sees: requests to join a company, and the
/// company each of their businesses belongs to.
@immutable
class MyCompanyLinks {
  const MyCompanyLinks({this.requests = const [], this.links = const []});

  factory MyCompanyLinks.fromJson(Object? json) {
    if (json == null) return const MyCompanyLinks();
    final j = Json.of(json);
    return MyCompanyLinks(
      requests: j.objects('requests').map((r) => IncomingCompanyRequest.fromJson(r.map)).toList(),
      links: j.objects('links').map((r) => IncomingCompanyRequest.fromJson(r.map)).toList(),
    );
  }

  final List<IncomingCompanyRequest> requests;

  /// Current links: [IncomingCompanyRequest.id] is empty for these.
  final List<IncomingCompanyRequest> links;
}

@immutable
class IncomingCompanyRequest {
  const IncomingCompanyRequest({
    required this.id,
    required this.businessId,
    required this.businessName,
    required this.companyId,
    required this.brandName,
    required this.legalName,
    required this.contactPhone,
    required this.contactEmail,
    this.message,
    this.date,
  });

  factory IncomingCompanyRequest.fromJson(Object? json) {
    final j = Json.of(json);
    return IncomingCompanyRequest(
      id: j.strOrNull('id') ?? '',
      businessId: j.str('business_id'),
      businessName: j.str('business_name'),
      companyId: j.str('company_id'),
      brandName: j.str('brand_name'),
      legalName: j.strOrNull('legal_name') ?? '',
      contactPhone: j.strOrNull('contact_phone') ?? '',
      contactEmail: j.strOrNull('contact_email') ?? '',
      message: j.strOrNull('message'),
      date: j.dateTimeOrNull('created_at') ?? j.dateTimeOrNull('linked_at'),
    );
  }

  final String id;
  final String businessId;
  final String businessName;
  final String companyId;
  final String brandName;
  final String legalName;
  final String contactPhone;
  final String contactEmail;
  final String? message;
  final DateTime? date;
}

/// Bookings, revenue and units for one row of the company report.
@immutable
class CompanyFigures {
  const CompanyFigures({
    this.bookings = 0,
    this.completed = 0,
    this.cancelled = 0,
    this.noShow = 0,
    this.revenue = const Money.zero(),
    this.kwh = 0,
  });

  factory CompanyFigures.fromJson(Json j) => CompanyFigures(
        bookings: j.integer('bookings', 0),
        completed: j.integer('completed', 0),
        cancelled: j.integer('cancelled', 0),
        noShow: j.integer('no_show', 0),
        revenue: Money(j.integer('revenue_paise', 0)),
        kwh: j.number('kwh', 0),
      );

  final int bookings;
  final int completed;
  final int cancelled;
  final int noShow;
  final Money revenue;
  final double kwh;

  /// Share of bookings that ended as a no-show (0..1).
  double get noShowRate => bookings == 0 ? 0 : noShow / bookings;
}

@immutable
class CompanyFranchiseRow {
  const CompanyFranchiseRow({required this.businessId, required this.name, required this.figures, this.city, this.stations = 0});

  factory CompanyFranchiseRow.fromJson(Json j) => CompanyFranchiseRow(
        businessId: j.str('business_id'),
        name: j.str('business_name'),
        city: j.strOrNull('city'),
        stations: j.integer('stations', 0),
        figures: CompanyFigures.fromJson(j),
      );

  final String businessId;
  final String name;
  final String? city;
  final int stations;
  final CompanyFigures figures;
}

@immutable
class CompanyStationRow {
  const CompanyStationRow({
    required this.stationId,
    required this.name,
    required this.businessId,
    required this.businessName,
    required this.figures,
    this.city = '',
    this.status = '',
  });

  factory CompanyStationRow.fromJson(Json j) => CompanyStationRow(
        stationId: j.str('station_id'),
        name: j.str('name'),
        businessId: j.str('business_id'),
        businessName: j.strOrNull('business_name') ?? '',
        city: j.strOrNull('city') ?? '',
        status: j.strOrNull('status') ?? '',
        figures: CompanyFigures.fromJson(j),
      );

  final String stationId;
  final String name;
  final String businessId;
  final String businessName;
  final String city;
  final String status;
  final CompanyFigures figures;
}

@immutable
class CompanyDay {
  const CompanyDay({required this.date, required this.bookings, required this.revenue, required this.kwh});

  factory CompanyDay.fromJson(Json j) => CompanyDay(
        date: DateTime.parse(j.str('date')),
        bookings: j.integer('bookings', 0),
        revenue: Money(j.integer('revenue_paise', 0)),
        kwh: j.number('kwh', 0),
      );

  final DateTime date;
  final int bookings;
  final Money revenue;
  final double kwh;
}

/// get_company_report: brand-wide numbers for a date range.
@immutable
class CompanyReport {
  const CompanyReport({
    required this.totals,
    this.upcoming = 0,
    this.customers = 0,
    this.prepaidBookings = 0,
    this.franchises = 0,
    this.activeStations = 0,
    this.daily = const [],
    this.byFranchise = const [],
    this.byStation = const [],
    this.notes = const [],
  });

  factory CompanyReport.fromJson(Object? json) {
    final j = Json.of(json);
    final t = Json.of(j['totals']);
    return CompanyReport(
      totals: CompanyFigures.fromJson(t),
      upcoming: t.integer('upcoming', 0),
      customers: t.integer('customers', 0),
      prepaidBookings: t.integer('prepaid_bookings', 0),
      franchises: t.integer('franchises', 0),
      activeStations: t.integer('active_stations', 0),
      daily: j.objects('daily').map(CompanyDay.fromJson).toList(),
      byFranchise: j.objects('by_franchise').map(CompanyFranchiseRow.fromJson).toList(),
      byStation: j.objects('by_station').map(CompanyStationRow.fromJson).toList(),
      notes: j['notes'] is List ? j.strings('notes') : const [],
    );
  }

  final CompanyFigures totals;
  final int upcoming;
  final int customers;
  final int prepaidBookings;
  final int franchises;
  final int activeStations;
  final List<CompanyDay> daily;
  final List<CompanyFranchiseRow> byFranchise;
  final List<CompanyStationRow> byStation;
  final List<String> notes;
}

/// "12.5 kWh" / "1,240 kWh".
String formatKwh(double kwh) {
  final whole = kwh == kwh.roundToDouble();
  final s = whole ? kwh.toStringAsFixed(0) : kwh.toStringAsFixed(1);
  final parts = s.split('.');
  final digits = parts[0];
  final buf = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) buf.write(',');
    buf.write(digits[i]);
  }
  return '${buf.toString()}${parts.length > 1 ? '.${parts[1]}' : ''} kWh';
}
