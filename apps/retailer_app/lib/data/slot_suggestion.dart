import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_models/shared_models.dart';

import 'models.dart';

/// How long a car takes to charge at one station's charger.
///
/// Speed is the slower of the charger and the car: on DC the car's average
/// fast-charging power (cars hold their peak only briefly), on AC the car's
/// on-board charger. 10% is added for charging losses. On DC, charging
/// above 80% runs at about half speed.
@immutable
class ChargePlan {
  const ChargePlan({
    required this.batteryKwh,
    required this.fromPercent,
    required this.toPercent,
    required this.powerKw,
    required this.dc,
    this.exactTo,
    this.requestedUnits,
  });

  /// Uses [car]'s speeds, or typical ones when they aren't known.
  factory ChargePlan.at(VehicleProfile car, {required int fromPercent, required int toPercent, required double chargerKw, required bool dc}) {
    final fast = dc && !car.acOnly;
    final carKw = fast ? (car.dcAvgKw ?? (car.dcKw == null ? typicalDcKw : car.dcKw! * 0.7)) : (car.acKw ?? typicalAcKw);
    final charger = chargerKw > 0 ? chargerKw : carKw;
    return ChargePlan(
      batteryKwh: car.batteryKwh,
      fromPercent: fromPercent,
      toPercent: toPercent,
      powerKw: math.min(charger, carKw),
      dc: fast,
    );
  }

  /// A charge of [units] kWh drawn from the charger (what the station
  /// bills), starting at [fromPercent]. Stops early when the battery is
  /// full ([batteryLimited]).
  factory ChargePlan.forUnits(VehicleProfile car, {required int fromPercent, required double units, required double chargerKw, required bool dc}) {
    final base = ChargePlan.at(car, fromPercent: fromPercent, toPercent: 100, chargerKw: chargerKw, dc: dc);
    final added = car.batteryKwh <= 0 ? 0.0 : math.max(0, units) / losses / car.batteryKwh * 100;
    final to = math.min(100.0, fromPercent + added);
    return ChargePlan(
      batteryKwh: car.batteryKwh,
      fromPercent: fromPercent,
      toPercent: to.ceil().clamp(0, 100),
      powerKw: base.powerKw,
      dc: base.dc,
      exactTo: to,
      requestedUnits: units,
    );
  }

  /// A charge worth [amount] at [pricePerKwh]: the units it buys.
  factory ChargePlan.forAmount(VehicleProfile car,
          {required int fromPercent, required Money amount, required Money pricePerKwh, required double chargerKw, required bool dc}) =>
      ChargePlan.forUnits(car,
          fromPercent: fromPercent, units: pricePerKwh.paise <= 0 ? 0 : amount.paise / pricePerKwh.paise, chargerKw: chargerKw, dc: dc);

  /// The plan for what the customer asked in the popup: a battery %, a
  /// number of units, or an amount (which needs the station's price).
  /// Null when an amount is asked and the station publishes no price.
  static ChargePlan? forGoal(VehicleProfile car, {required double chargerKw, required bool dc, Money? pricePerKwh}) {
    switch (car.goal) {
      case ChargeGoal.percent:
        return ChargePlan.at(car, fromPercent: car.fromPercent, toPercent: car.toPercent, chargerKw: chargerKw, dc: dc);
      case ChargeGoal.units:
        return ChargePlan.forUnits(car, fromPercent: car.fromPercent, units: car.units ?? 0, chargerKw: chargerKw, dc: dc);
      case ChargeGoal.amount:
        if (pricePerKwh == null || pricePerKwh.paise <= 0) return null;
        return ChargePlan.forAmount(car,
            fromPercent: car.fromPercent, amount: Money((car.amountRupees ?? 0) * 100), pricePerKwh: pricePerKwh, chargerKw: chargerKw, dc: dc);
    }
  }

  /// Used when a car entered by hand has no speeds.
  static const typicalAcKw = 7.2;
  static const typicalDcKw = 30.0;
  static const losses = 1.10;

  /// Share of full speed above [taperFrom]% on DC.
  static const taper = 0.5;
  static const taperFrom = 80;

  final double batteryKwh;
  final int fromPercent;
  final int toPercent;
  final double powerKw;
  final bool dc;

  /// The exact battery % a units or amount charge ends at; [toPercent] is
  /// it rounded up. Null for a charge to a battery %.
  final double? exactTo;

  /// Units (kWh at the charger) asked for, or null for a charge to a %.
  final double? requestedUnits;

  /// The customer asked for a fixed number of units or an amount.
  bool get fixedAmount => requestedUnits != null;

  /// The battery fills before all [requestedUnits] are drawn.
  bool get batteryLimited => requestedUnits != null && billedKwh() < requestedUnits! - 0.05;

  /// Where the charge ends, in battery %.
  double get target => exactTo ?? toPercent.toDouble();

  bool get noChargeNeeded => target <= fromPercent + 0.001;

  /// Energy the battery takes, in kWh.
  double get energyKwh => batteryKwh * math.max(0, target - fromPercent) / 100;

  double get _taperFrom => dc ? taperFrom.toDouble() : 101;

  /// Minutes from [fromPercent] to [toPercent], losses included.
  double get minutes {
    if (noChargeNeeded || powerKw <= 0) return 0;
    final from = fromPercent.toDouble();
    final to = target;
    final fast = math.max(0, math.min(to, _taperFrom) - from) * batteryKwh / 100;
    final slow = math.max(0, to - math.max(from, _taperFrom)) * batteryKwh / 100;
    return (fast / powerKw + slow / (powerKw * taper)) * 60 * losses;
  }

  /// Battery % after charging for [slotMinutes], at most [target].
  int percentAfter(int slotMinutes) => _after(slotMinutes).floor();

  double _after(int slotMinutes) {
    if (powerKw <= 0 || batteryKwh <= 0) return fromPercent.toDouble();
    var hours = slotMinutes / 60 / losses;
    var pct = fromPercent.toDouble();
    if (pct < _taperFrom) {
      final toTaper = (_taperFrom - pct) * batteryKwh / 100 / powerKw;
      if (hours <= toTaper) return math.min(target, pct + hours * powerKw / batteryKwh * 100);
      hours -= toTaper;
      pct = _taperFrom;
    }
    return math.min(target, math.min(100.0, pct + hours * powerKw * taper / batteryKwh * 100));
  }

  /// Energy drawn from the charger in [slotMinutes] (or for the whole
  /// charge), losses included: what the station bills.
  double billedKwh([int? slotMinutes]) {
    final to = slotMinutes == null ? target : _after(slotMinutes);
    return batteryKwh * math.max(0, to - fromPercent) / 100 * losses;
  }
}

/// The slot length to suggest for a [ChargePlan], from the lengths the
/// station offers (shortest first).
@immutable
class SlotSuggestion {
  const SlotSuggestion._({required this.plan, this.minutes, this.capped = false, this.shortened = false});

  /// The shortest length that covers the charge. If even the longest
  /// length is too short, the longest ([capped]). If the charge goes
  /// above 80% and a shorter length already reaches within
  /// [tailTolerance]% of the target, that shorter one ([shortened]), so
  /// the last few percent don't cost a much longer slot.
  factory SlotSuggestion.pick(ChargePlan plan, List<int> lengths) {
    if (plan.noChargeNeeded || lengths.isEmpty) return SlotSuggestion._(plan: plan);
    final need = plan.minutes.ceil();
    final sorted = [...lengths]..sort();
    final fit = sorted.where((m) => m >= need).firstOrNull;
    if (fit == null) return SlotSuggestion._(plan: plan, minutes: sorted.last, capped: true);
    final shorter = sorted.where((m) => m < fit).lastOrNull;
    // Not for a number of units or an amount: that is what was asked for.
    if (shorter != null &&
        !plan.fixedAmount &&
        plan.toPercent > ChargePlan.taperFrom &&
        plan.percentAfter(shorter) >= plan.toPercent - tailTolerance) {
      return SlotSuggestion._(plan: plan, minutes: shorter, shortened: true);
    }
    return SlotSuggestion._(plan: plan, minutes: fit);
  }

  static const tailTolerance = 5;

  final ChargePlan plan;

  /// Suggested length; null when no charging is needed.
  final int? minutes;

  /// The charge needs longer than the station's longest slot.
  final bool capped;

  /// A shorter slot that stops a little below the target.
  final bool shortened;

  bool get noChargeNeeded => plan.noChargeNeeded;

  /// Charging minutes needed for the whole charge, rounded up.
  int get neededMinutes => plan.minutes.ceil();

  /// Battery % the suggested length reaches.
  int get reachPercent => minutes == null ? plan.fromPercent : plan.percentAfter(minutes!);

  /// Battery % a length of [slotMinutes] reaches.
  int reachFor(int slotMinutes) => plan.percentAfter(slotMinutes);

  /// Units drawn in [slotMinutes] (default: the suggested length).
  double unitsFor([int? slotMinutes]) => plan.billedKwh(slotMinutes ?? minutes);

  /// Estimated energy cost at the station for [slotMinutes] (default: the
  /// suggested length), cheapest and dearest compatible charger. Null when
  /// the station publishes no price.
  (Money, Money)? cost(List<Money> prices, [int? slotMinutes]) {
    if (prices.isEmpty || noChargeNeeded) return null;
    final kwh = plan.billedKwh(slotMinutes ?? minutes);
    final sorted = [...prices]..sort((a, b) => a.paise.compareTo(b.paise));
    // Whole rupees: it's an estimate.
    Money of(Money p) => Money((p.paise * kwh / 100).round() * 100);
    return (of(sorted.first), of(sorted.last));
  }
}

/// "27.5" or "30": units (kWh) to one decimal, no trailing ".0".
String unitsText(double units) {
  final s = units.toStringAsFixed(1);
  return s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
}

/// "₹535" for a whole-rupee amount, "₹18.50" otherwise.
String rupeesText(Money m) => m.format().replaceFirst(RegExp(r'\.00$'), '');
