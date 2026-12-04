import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';

import 'providers.dart';

/// Where the customer needs help: from GPS, or a spot set on the map when
/// GPS is off or wrong.
@immutable
class AssistSpot {
  const AssistSpot(this.latitude, this.longitude, {this.accuracyM, this.manual = false});
  final double latitude;
  final double longitude;
  final double? accuracyM;
  final bool manual;

  String get source => manual ? 'manual' : 'gps';
}

final assistSpotProvider = NotifierProvider<AssistSpotController, AssistSpot?>(AssistSpotController.new);

class AssistSpotController extends Notifier<AssistSpot?> {
  @override
  AssistSpot? build() => null;

  void set(AssistSpot? spot) => state = spot;
}

typedef NearbyQuery = ({double lat, double lng});

/// Verified garages within 5 km; works for guests too.
final nearbyGaragesProvider = FutureProvider.autoDispose.family<List<NearbyGarage>, NearbyQuery>(
  (ref, q) => ref.watch(assistanceRepositoryProvider).nearbyGarages(latitude: q.lat, longitude: q.lng),
);

/// The signed-in customer's open request, or null. Re-read when the app
/// starts, so a request survives the app being closed.
final openAssistProvider = FutureProvider<AssistanceRequest?>((ref) async {
  final id = ref.watch(customerIdProvider).value;
  if (id == null) return null;
  return ref.watch(assistanceRepositoryProvider).myRequest();
});

final assistHistoryProvider = FutureProvider.autoDispose<List<AssistanceRequest>>((ref) async {
  final id = ref.watch(customerIdProvider).value;
  if (id == null) return const [];
  return ref.watch(assistanceRepositoryProvider).myRequests();
});
