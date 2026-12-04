import 'package:flutter/foundation.dart';
import 'package:shared_models/shared_models.dart';

import 'models.dart';

/// One connector type at a station, with the chargers that have it: the
/// rows of the "Choose connector" step, for walk-in and advance booking.
@immutable
class ConnectorGroup {
  const ConnectorGroup({required this.type, required this.points});

  final ConnectorType type;

  /// Bookable chargers with this connector.
  final List<PointInfo> points;

  int get total => points.length;

  /// Some charger opened this connector for advance booking.
  bool get advance => points.any((p) => p.connectors.any((c) => c.type.wire == type.wire && c.advance));

  /// Chargers free right now (live status): what a walk-in can use.
  List<PointInfo> get freeNow => points.where((p) => p.status == PointStatus.available).toList();

  bool get dc => points.any((p) => p.currentType == CurrentType.dc);
  bool get ac => points.any((p) => p.currentType != CurrentType.dc);

  /// Fastest charger with this connector, in kW (the connector's own
  /// rating when it has one).
  double get maxPowerKw {
    var best = 0.0;
    for (final p in points) {
      for (final c in p.connectors.where((c) => c.type.wire == type.wire)) {
        final kw = (c.maxPowerKw ?? 0) > 0 ? c.maxPowerKw! : p.maxPowerKw;
        if (kw > best) best = kw;
      }
    }
    return best;
  }

  /// Power of the fastest charger free right now (what a walk-in gets),
  /// or [maxPowerKw] when none is free.
  double get freePowerKw {
    final free = freeNow;
    if (free.isEmpty) return maxPowerKw;
    return ConnectorGroup(type: type, points: free).maxPowerKw;
  }

  /// Price per unit at the fastest free charger, else the cheapest.
  Money? get walkInPrice {
    final free = freeNow..sort((a, b) => b.maxPowerKw.compareTo(a.maxPowerKw));
    return free.map((p) => p.pricePerKwh).nonNulls.firstOrNull ?? priceRange?.$1;
  }

  /// Cheapest and dearest published price per unit (kWh); null when no
  /// charger with this connector publishes one.
  (Money, Money)? get priceRange {
    final prices = [for (final p in points) ?p.pricePerKwh]..sort((a, b) => a.paise.compareTo(b.paise));
    if (prices.isEmpty) return null;
    return (prices.first, prices.last);
  }

  /// Longest charge one booking may take on these chargers, in minutes.
  int maxMinutes(SlotPolicy policy) {
    final pointMax = points.fold<int>(0, (m, p) => p.maxBookingMinutes > m ? p.maxBookingMinutes : m);
    return pointMax == 0 ? policy.maxBookingMinutes : (pointMax < policy.maxBookingMinutes ? pointMax : policy.maxBookingMinutes);
  }
}

/// The station's connector types, each with its bookable chargers, in the
/// order the station lists them. Chargers that take no bookings are left out.
List<ConnectorGroup> connectorGroups(StationDetail d) {
  final byType = <String, (ConnectorType, List<PointInfo>)>{};
  for (final p in d.points.where((p) => p.bookable)) {
    for (final c in p.connectors) {
      final list = byType.putIfAbsent(c.type.wire, () => (c.type, <PointInfo>[])).$2;
      if (!list.any((x) => x.id == p.id)) list.add(p);
    }
  }
  return [for (final e in byType.values) ConnectorGroup(type: e.$1, points: e.$2)];
}
