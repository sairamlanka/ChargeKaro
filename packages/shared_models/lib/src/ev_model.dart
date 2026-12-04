import 'package:meta/meta.dart';

import 'json.dart';

/// A car in ChargeKaro's list, used to suggest how long to book. Staff
/// keep the list up to date in the Admin app.
@immutable
class EvModel {
  const EvModel({
    required this.id,
    required this.brand,
    required this.model,
    required this.batteryKwh,
    required this.acKw,
    this.variant,
    this.dcKw,
    this.dcAvgKw,
    this.connector = 'ccs2',
    this.sortOrder = 100,
    this.isActive = true,
  });

  factory EvModel.fromJson(Object? json) {
    final j = Json.of(json);
    return EvModel(
      id: j.str('id'),
      brand: j.str('brand'),
      model: j.str('model'),
      variant: j.strOrNull('variant'),
      batteryKwh: j.number('battery_kwh', 0),
      acKw: j.number('ac_kw', 0),
      dcKw: j['dc_kw'] == null ? null : j.number('dc_kw'),
      dcAvgKw: j['dc_avg_kw'] == null ? null : j.number('dc_avg_kw'),
      connector: j.strOrNull('connector') ?? 'ccs2',
      sortOrder: j.integer('sort_order', 100),
      isActive: j['is_active'] != false,
    );
  }

  final String id;
  final String brand;
  final String model;

  /// E.g. "Long Range" or "45 kWh". Null when the car has one version.
  final String? variant;
  final double batteryKwh;

  /// Fastest AC charging the car accepts (its on-board charger).
  final double acKw;

  /// Peak DC fast-charging power. Null: the car can't fast charge.
  final double? dcKw;

  /// Average DC power over a 20 -> 80% fast charge. Null: not known.
  final double? dcAvgKw;

  /// Connector code from the connector list (usually ccs2).
  final String connector;
  final int sortOrder;
  final bool isActive;

  bool get fastCharges => dcKw != null;

  /// "Tata Nexon.ev 45 kWh".
  String get name => [brand, model, ?variant].join(' ');
}
