import 'package:meta/meta.dart';

import 'json.dart';

/// A customer's "Report a problem" (station or booking), for the admin panel.
@immutable
class CustomerReport {
  const CustomerReport({
    required this.id,
    required this.reference,
    required this.kind,
    required this.status,
    required this.createdAt,
    this.message,
    this.resolvedAt,
    this.adminNote,
    this.stationId,
    this.stationName,
    this.stationCity,
    this.bookingReference,
  });

  factory CustomerReport.fromJson(Object? json) {
    final j = Json.of(json);
    return CustomerReport(
      id: j.str('id'),
      reference: j.strOrNull('reference') ?? '',
      kind: j.strOrNull('kind') ?? 'other',
      status: j.strOrNull('status') ?? 'open',
      createdAt: j.dateTime('created_at'),
      message: j.strOrNull('message'),
      resolvedAt: j.dateTimeOrNull('resolved_at'),
      adminNote: j.strOrNull('admin_note'),
      stationId: j.strOrNull('station_id'),
      stationName: j.strOrNull('station_name'),
      stationCity: j.strOrNull('station_city'),
      bookingReference: j.strOrNull('booking_reference'),
    );
  }

  final String id;
  final String reference;

  /// customer_report_kind wire value, e.g. point_broken.
  final String kind;

  /// open, acknowledged or resolved.
  final String status;
  final DateTime createdAt;
  final String? message;
  final DateTime? resolvedAt;
  final String? adminNote;
  final String? stationId;
  final String? stationName;
  final String? stationCity;
  final String? bookingReference;

  /// "point_broken" -> "Point broken".
  String get kindLabel {
    final s = kind.replaceAll('_', ' ');
    return s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);
  }
}
