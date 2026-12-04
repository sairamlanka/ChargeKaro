import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'checkin/checkin_state.dart';
import 'push.dart';

/// The business the user is working in. Most users belong to one; owners of
/// several can switch from the More tab.
class SelectedBusiness extends Notifier<String?> {
  // Cleared whenever a different account signs in, so nothing chosen by the
  // previous account carries over.
  @override
  String? build() {
    ref.watch(sessionUserIdProvider);
    return null;
  }

  void select(String id) => state = id;
}

final selectedBusinessIdProvider = NotifierProvider<SelectedBusiness, String?>(SelectedBusiness.new);

final currentAccessProvider = Provider<BusinessAccess?>((ref) {
  // While the list reloads for a newly signed-in account, show nothing rather
  // than the previous account's businesses.
  final access = ref.watch(businessAccessProvider);
  if (access.isReloading) return null;
  final list = access.value ?? const [];
  if (list.isEmpty) return null;
  final id = ref.watch(selectedBusinessIdProvider);
  return list.firstWhere((a) => a.businessId == id, orElse: () => list.first);
});

final stationsProvider = FutureProvider.autoDispose<List<Station>>((ref) async {
  ref.watch(sessionUserIdProvider);
  final access = ref.watch(currentAccessProvider);
  if (access == null) return const [];
  return ref.watch(stationRepositoryProvider).stations(access.businessId);
});

/// Station used by Bookings and Check-in. Defaults to the first active one.
class SelectedStation extends Notifier<String?> {
  @override
  String? build() {
    ref.watch(sessionUserIdProvider);
    return null;
  }

  void select(String id) => state = id;
}

final selectedStationIdProvider = NotifierProvider<SelectedStation, String?>(SelectedStation.new);

final currentStationProvider = Provider<Station?>((ref) {
  final stations = ref.watch(stationsProvider);
  if (stations.isReloading) return null;
  final list = stations.value ?? const [];
  if (list.isEmpty) return null;
  final id = ref.watch(selectedStationIdProvider);
  return list.where((s) => s.id == id).firstOrNull ??
      list.where((s) => s.status == StationStatus.active).firstOrNull ??
      list.first;
});

final stationProvider = FutureProvider.autoDispose.family<Station, String>((ref, id) => ref.watch(stationRepositoryProvider).station(id));
final pointsProvider =
    FutureProvider.autoDispose.family<List<ChargingPoint>, String>((ref, id) => ref.watch(stationRepositoryProvider).points(id));
/// Connector requests for one station, newest first.
final connectorRequestsProvider = FutureProvider.autoDispose
    .family<List<ConnectorRequest>, String>((ref, id) => ref.watch(connectorRepositoryProvider).requests(stationId: id));
final hoursProvider =
    FutureProvider.autoDispose.family<List<OperatingHours>, String>((ref, id) => ref.watch(stationRepositoryProvider).hours(id));
final policyProvider =
    FutureProvider.autoDispose.family<BookingPolicy, String>((ref, id) => ref.watch(stationRepositoryProvider).policy(id));
final applicationProvider = FutureProvider.autoDispose.family<StationApplication?, String>(
    (ref, stationId) => ref.watch(onboardingRepositoryProvider).applicationForStation(stationId));

Future<void> signOut(AuthRepository auth, NotificationRepository notifications) async {
  await Push.unregister(notifications);
  await auth.signOut();
  // Offline check-in lists go with the session; unsynced scans stay until they sync.
  try {
    await OfflineStore.clearCaches(await SharedPreferences.getInstance());
  } catch (_) {
    // Not fatal: the cache expires on its own after 12 hours.
  }
}

// ---- Roadside assistance (garages) ------------------------------------------

/// Garages of the current business the member can see.
final garagesProvider = FutureProvider.autoDispose<List<Garage>>((ref) async {
  ref.watch(sessionUserIdProvider);
  final access = ref.watch(currentAccessProvider);
  if (access == null || !access.offersGarage) return const [];
  return ref.watch(assistanceRepositoryProvider).myGarages(access.businessId);
});

final garageProvider = FutureProvider.autoDispose.family<Garage, String>((ref, id) => ref.watch(assistanceRepositoryProvider).garage(id));

/// Garage ids whose roadside requests this member answers.
final respondGarageIdsProvider = Provider<List<String>>((ref) {
  final access = ref.watch(currentAccessProvider);
  if (access == null || !access.showsGarage) return const [];
  if (!access.isOwner && !access.permissions.contains(BusinessPermission.assistRespond)) return const [];
  return access.garageIds;
});

/// Pending offers and active jobs. Refreshes on Realtime changes, and every
/// 15 seconds as a fallback when the Realtime connection drops.
final garageInboxProvider = StreamProvider.autoDispose<GarageInbox>((ref) async* {
  final ids = ref.watch(respondGarageIdsProvider);
  if (ids.isEmpty) {
    yield GarageInbox.empty;
    return;
  }
  final repo = ref.watch(assistanceRepositoryProvider);
  final kicks = StreamController<void>();
  final sub = repo.garageChanges(ids).listen(kicks.add);
  final timer = Timer.periodic(const Duration(seconds: 15), (_) => kicks.add(null));
  ref.onDispose(() {
    sub.cancel();
    timer.cancel();
    kicks.close();
  });
  GarageInbox? last;
  Future<GarageInbox?> load() async {
    try {
      return last = await repo.inbox();
    } catch (_) {
      // Offline: keep showing the last list; the next kick retries.
      return last;
    }
  }

  final first = await load();
  yield first ?? GarageInbox.empty;
  await for (final _ in kicks.stream) {
    final next = await load();
    if (next != null) yield next;
  }
});

final garageHistoryProvider =
    FutureProvider.autoDispose<List<GarageRequest>>((ref) => ref.watch(assistanceRepositoryProvider).history());
