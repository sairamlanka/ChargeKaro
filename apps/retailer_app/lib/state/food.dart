import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_models/shared_models.dart';

import '../data/food_models.dart';
import 'providers.dart';

/// Restaurants near a booking's station, and its food orders.
final foodForBookingProvider = FutureProvider.autoDispose.family<FoodForBooking, String>(
  (ref, bookingId) => ref.watch(retailRepositoryProvider).foodForBooking(bookingId),
);

typedef FoodMenuKey = ({String bookingId, String restaurantId});

final foodMenuProvider = FutureProvider.autoDispose.family<FoodMenu, FoodMenuKey>(
  (ref, k) => ref.watch(retailRepositoryProvider).foodMenu(k.bookingId, k.restaurantId),
);

final myFoodOrdersProvider = FutureProvider.autoDispose<List<CustomerFoodOrder>>(
  (ref) => ref.watch(retailRepositoryProvider).myFoodOrders(),
);

final foodOrderProvider = FutureProvider.autoDispose.family<CustomerFoodOrder, String>(
  (ref, id) => ref.watch(retailRepositoryProvider).myFoodOrder(id),
);

/// The cart. One booking and one restaurant at a time, like a food app:
/// adding from another restaurant asks first, then starts a new cart.
final foodCartProvider = NotifierProvider<FoodCartController, FoodCart?>(FoodCartController.new);

class FoodCartController extends Notifier<FoodCart?> {
  @override
  FoodCart? build() => null;

  /// True when adding from this restaurant would replace the current cart.
  bool wouldReplace(String bookingId, String restaurantId) {
    final c = state;
    return c != null && !c.isEmpty && (c.bookingId != bookingId || c.restaurantId != restaurantId);
  }

  void setQuantity({required String bookingId, required FoodPlace place, required MenuItem item, required int quantity}) {
    var c = state;
    if (c == null || c.bookingId != bookingId || c.restaurantId != place.id) {
      c = FoodCart(bookingId: bookingId, restaurantId: place.id, restaurantName: place.name);
    }
    final lines = Map<String, CartLine>.of(c.lines);
    final q = quantity.clamp(0, 20);
    if (q == 0) {
      lines.remove(item.id);
    } else {
      lines[item.id] = CartLine(item: item, quantity: q);
    }
    state = c.copyWith(lines: lines);
  }

  void setNote(String note) {
    final c = state;
    if (c != null) state = c.copyWith(note: note);
  }

  /// Drops items the restaurant no longer offers (menu refreshed).
  void syncWith(FoodMenu menu) {
    final c = state;
    if (c == null || c.restaurantId != menu.place.id) return;
    final byId = {for (final i in menu.items) i.id: i};
    final lines = <String, CartLine>{
      for (final l in c.lines.values)
        if (byId[l.item.id]?.isAvailable == true) l.item.id: CartLine(item: byId[l.item.id]!, quantity: l.quantity),
    };
    if (lines.length != c.lines.length || lines.values.any((l) => l.item.price != c.lines[l.item.id]!.item.price)) {
      state = c.copyWith(lines: lines);
    }
  }

  void clear() => state = null;
}

/// A restaurant's menu opened from the QR on its counter.
final scannedMenuProvider = FutureProvider.autoDispose.family<ScannedRestaurantMenu, String>(
  (ref, restaurantId) {
    // Signing in changes which bookings can order.
    ref.watch(customerIdProvider);
    return ref.watch(retailRepositoryProvider).restaurantMenu(restaurantId);
  },
);
