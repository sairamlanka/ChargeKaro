import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';

import '../../state.dart';

/// Restaurants of the current business the member can see.
final restaurantsProvider = FutureProvider.autoDispose<List<Restaurant>>((ref) async {
  ref.watch(sessionUserIdProvider);
  final access = ref.watch(currentAccessProvider);
  if (access == null || !access.offersRestaurant) return const [];
  return ref.watch(restaurantRepositoryProvider).myRestaurants(access.businessId);
});

/// One restaurant with its menu.
final restaurantProvider =
    FutureProvider.autoDispose.family<Restaurant, String>((ref, id) => ref.watch(restaurantRepositoryProvider).restaurant(id));

/// Restaurants whose food orders this member handles.
final orderRestaurantsProvider = Provider.autoDispose<List<Restaurant>>((ref) {
  final access = ref.watch(currentAccessProvider);
  if (access == null || !access.showsRestaurant) return const [];
  final list = ref.watch(restaurantsProvider).value ?? const <Restaurant>[];
  return list
      .where((r) => r.status != RestaurantStatus.deactivated && access.canRestaurant(BusinessPermission.foodOrders, restaurantId: r.id))
      .toList();
});

/// Restaurant picked on the Orders tab (null = the first one).
class SelectedRestaurant extends Notifier<String?> {
  @override
  String? build() {
    ref.watch(sessionUserIdProvider);
    return null;
  }

  void select(String id) => state = id;
}

final selectedRestaurantIdProvider = NotifierProvider<SelectedRestaurant, String?>(SelectedRestaurant.new);

final currentOrderRestaurantProvider = Provider.autoDispose<Restaurant?>((ref) {
  final list = ref.watch(orderRestaurantsProvider);
  if (list.isEmpty) return null;
  final id = ref.watch(selectedRestaurantIdProvider);
  return list.where((r) => r.id == id).firstOrNull ?? list.first;
});

/// Today's orders (open ones first). Refreshes on Realtime changes, and every
/// 20 seconds as a fallback when the Realtime connection drops.
final foodOrdersProvider = StreamProvider.autoDispose.family<List<FoodOrder>, String>((ref, restaurantId) async* {
  final repo = ref.watch(restaurantRepositoryProvider);
  final kicks = StreamController<void>();
  final sub = repo.orderChanges(restaurantId).listen(kicks.add);
  final timer = Timer.periodic(const Duration(seconds: 20), (_) => kicks.add(null));
  ref.onDispose(() {
    sub.cancel();
    timer.cancel();
    kicks.close();
  });
  List<FoodOrder>? last;
  Future<List<FoodOrder>?> load() async {
    try {
      return last = await repo.orders(restaurantId);
    } catch (_) {
      // Offline: keep showing the last list; the next kick retries.
      return last;
    }
  }

  final first = await load();
  if (first == null) {
    // Surface the first failure so the page can offer a retry.
    yield await repo.orders(restaurantId);
  } else {
    yield first;
  }
  await for (final _ in kicks.stream) {
    final next = await load();
    if (next != null) yield next;
  }
});

/// Older orders, for the History list.
final foodOrderHistoryProvider = FutureProvider.autoDispose
    .family<List<FoodOrder>, String>((ref, restaurantId) => ref.watch(restaurantRepositoryProvider).orders(restaurantId, scope: 'all'));

/// New orders waiting for accept across all my restaurants (for the tab badge).
final newFoodOrderCountProvider = Provider.autoDispose<int>((ref) {
  var n = 0;
  for (final r in ref.watch(orderRestaurantsProvider)) {
    n += (ref.watch(foodOrdersProvider(r.id)).value ?? const <FoodOrder>[]).where((o) => o.status == FoodOrderStatus.placed).length;
  }
  return n;
});

/// Today's and open food orders of every restaurant I handle, soonest
/// ready first. Shown next to the station bookings.
final allFoodOrdersProvider = Provider.autoDispose<AsyncValue<List<FoodOrder>>>((ref) {
  final out = <FoodOrder>[];
  for (final r in ref.watch(orderRestaurantsProvider)) {
    final v = ref.watch(foodOrdersProvider(r.id));
    if (!v.hasValue) return v.hasError ? AsyncError(v.error!, v.stackTrace ?? StackTrace.current) : const AsyncLoading();
    out.addAll(v.value!);
  }
  out.sort((a, b) {
    final open = (b.status.isOpen ? 1 : 0) - (a.status.isOpen ? 1 : 0);
    return open != 0 ? open : a.readyBy.compareTo(b.readyBy);
  });
  return AsyncData(out);
});

/// Food orders from my restaurants linked to one charging booking.
final foodOrdersForBookingProvider = Provider.autoDispose.family<List<FoodOrder>, String>((ref, bookingId) =>
    (ref.watch(allFoodOrdersProvider).value ?? const <FoodOrder>[]).where((o) => o.bookingId == bookingId).toList());
