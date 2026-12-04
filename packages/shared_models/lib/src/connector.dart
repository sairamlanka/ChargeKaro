import 'package:meta/meta.dart';

import 'enums.dart';
import 'json.dart';

/// One plug type in the connector list owners pick from and customers filter by.
@immutable
class ConnectorCatalogEntry {
  const ConnectorCatalogEntry({
    required this.code,
    required this.label,
    required this.currentType,
    this.hint,
    this.sortOrder = 0,
    this.isActive = true,
    this.inUse = false,
  });

  factory ConnectorCatalogEntry.fromJson(Object? json) {
    final j = Json.of(json);
    return ConnectorCatalogEntry(
      code: j.str('code'),
      label: j.str('label'),
      currentType: CurrentType.parse(j.strOrNull('current_type')),
      hint: j.strOrNull('hint'),
      sortOrder: j.integer('sort_order', 0),
      isActive: j['is_active'] != false,
      inUse: j['in_use'] == true,
    );
  }

  final String code;
  final String label;
  final CurrentType currentType;

  /// Which cars use it, e.g. "Nexon EV, MG ZS EV".
  final String? hint;
  final int sortOrder;
  final bool isActive;

  /// A bookable point at a live station has it.
  final bool inUse;

  /// The connector, named as in this list (staff may have renamed it).
  ConnectorType get type {
    ConnectorType.register(code, label);
    return ConnectorType.parse(code);
  }
}

enum ConnectorRequestStatus {
  pending('pending', 'Pending'),
  approved('approved', 'Approved'),
  rejected('rejected', 'Rejected');

  const ConnectorRequestStatus(this.wire, this.label);
  final String wire;
  final String label;

  static ConnectorRequestStatus parse(String? wire) => values.firstWhere((v) => v.wire == wire, orElse: () => pending);
}

/// An owner's request to add a plug type that is not in the list yet.
@immutable
class ConnectorRequest {
  const ConnectorRequest({
    required this.id,
    required this.label,
    required this.currentType,
    required this.status,
    required this.photoPath,
    required this.chargingPointId,
    required this.stationId,
    required this.createdAt,
    this.maxPowerKw,
    this.cars,
    this.code,
    this.decisionNote,
    this.decidedAt,
    this.appliedAt,
    this.businessName,
    this.stationName,
    this.stationStatus,
    this.pointCode,
    this.requestedByName,
    this.newOwner = false,
    this.similar = const [],
  });

  factory ConnectorRequest.fromJson(Object? json) {
    final j = Json.of(json);
    final similar = j['similar'];
    return ConnectorRequest(
      id: j.str('id'),
      label: j.str('label'),
      currentType: CurrentType.parse(j.strOrNull('current_type')),
      maxPowerKw: j['max_power_kw'] == null ? null : j.number('max_power_kw'),
      cars: j.strOrNull('cars'),
      photoPath: j.str('photo_path'),
      status: ConnectorRequestStatus.parse(j.strOrNull('status')),
      code: j.strOrNull('code'),
      decisionNote: j.strOrNull('decision_note'),
      decidedAt: j.dateTimeOrNull('decided_at'),
      appliedAt: j.dateTimeOrNull('applied_at'),
      createdAt: j.dateTime('created_at'),
      businessName: j.strOrNull('business_name'),
      stationId: j.str('station_id'),
      stationName: j.strOrNull('station_name'),
      stationStatus: j.strOrNull('station_status'),
      chargingPointId: j.str('charging_point_id'),
      pointCode: j.strOrNull('point_code'),
      requestedByName: j.strOrNull('requested_by_name'),
      newOwner: j['new_owner'] == true,
      similar: similar is List ? similar.map((e) => '$e').toList() : const [],
    );
  }

  final String id;
  final String label;
  final CurrentType currentType;
  final num? maxPowerKw;
  final String? cars;
  final String photoPath;
  final ConnectorRequestStatus status;

  /// The approved connector's code (new or an existing one).
  final String? code;
  final String? decisionNote;
  final DateTime? decidedAt;
  final DateTime? appliedAt;
  final DateTime createdAt;
  final String? businessName;
  final String stationId;
  final String? stationName;
  final String? stationStatus;
  final String chargingPointId;
  final String? pointCode;
  final String? requestedByName;

  /// The station is still a draft: decided with the business application.
  final bool newOwner;

  /// Existing connectors with a similar name, to help the reviewer.
  final List<String> similar;

  bool get isPending => status == ConnectorRequestStatus.pending;
}

/// What happened when an owner asked for a connector.
@immutable
class ConnectorRequestResult {
  const ConnectorRequestResult({required this.pending, this.requestId, this.code});

  factory ConnectorRequestResult.fromJson(Object? json) {
    final j = Json.of(json);
    return ConnectorRequestResult(
      pending: j.strOrNull('status') == 'pending',
      requestId: j.strOrNull('request_id'),
      code: j.strOrNull('code'),
    );
  }

  /// False when the name was already in the list: use [code] instead.
  final bool pending;
  final String? requestId;
  final String? code;
}
