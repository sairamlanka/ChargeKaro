import 'package:flutter/foundation.dart';
import 'package:shared_models/shared_models.dart';

/// A restaurant near the booking's station, as the customer sees it.
@immutable
class FoodPlace {
  const FoodPlace({
    required this.id,
    required this.name,
    required this.distanceM,
    required this.openNow,
    required this.openAtSlot,
    required this.acceptingOrders,
    this.cuisine,
    this.description,
    this.address,
    this.latitude,
    this.longitude,
    this.phone,
    this.discountPercent = 0,
    this.gstPercent = 5,
    this.avgRating,
    this.ratingCount = 0,
    this.opensNext,
    this.minPrepMinutes,
    this.itemCount = 0,
    this.photoPath,
    this.vegOnly = false,
  });

  factory FoodPlace.fromJson(Object? json) {
    final j = Json.of(json);
    final address = [j.strOrNull('address_line1'), j.strOrNull('address_line2'), j.strOrNull('city')]
        .whereType<String>()
        .where((s) => s.trim().isNotEmpty)
        .join(', ');
    return FoodPlace(
      id: j.str('id'),
      name: j.str('name'),
      cuisine: j.strOrNull('cuisine'),
      description: j.strOrNull('description'),
      address: address.isEmpty ? null : address,
      latitude: j['latitude'] == null ? null : j.number('latitude'),
      longitude: j['longitude'] == null ? null : j.number('longitude'),
      phone: j.strOrNull('contact_phone'),
      distanceM: j.integer('distance_m', 0),
      discountPercent: j.number('discount_percent', 0),
      gstPercent: j.number('gst_percent', 5),
      avgRating: j['avg_rating'] == null ? null : j.number('avg_rating'),
      ratingCount: j.integer('rating_count', 0),
      openNow: j.boolean('open_now'),
      openAtSlot: j.boolean('open_at_slot'),
      opensNext: j.strOrNull('opens_next'),
      acceptingOrders: j.boolean('accepting_orders', true),
      minPrepMinutes: j.intOrNull('min_prep_minutes'),
      itemCount: j.integer('item_count', 0),
      photoPath: j.strOrNull('photo_path'),
      vegOnly: j.boolean('veg_only'),
    );
  }

  final String id;
  final String name;
  final String? cuisine;
  final String? description;
  final String? address;
  final double? latitude;
  final double? longitude;
  final String? phone;
  final int distanceM;
  final double discountPercent;
  final double gstPercent;
  final double? avgRating;
  final int ratingCount;
  final bool openNow;
  final bool openAtSlot;

  /// Next opening time today or tomorrow, "HH:MM" India time.
  final String? opensNext;
  final bool acceptingOrders;
  final int? minPrepMinutes;
  final int itemCount;
  final String? photoPath;
  final bool vegOnly;

  /// Can take an order for this booking right now.
  bool get orderable => openNow && openAtSlot && acceptingOrders;
}

/// Why food can't be ordered for a booking (server block_reason).
enum FoodBlock { none, notConfirmed, tooLate }

FoodBlock _block(String? s) => switch (s) {
      'booking_not_confirmed' => FoodBlock.notConfirmed,
      'too_late' => FoodBlock.tooLate,
      _ => FoodBlock.none,
    };

/// Restaurants near a booking, plus the food already ordered for it.
@immutable
class FoodForBooking {
  const FoodForBooking({
    required this.bookingId,
    required this.readyBy,
    required this.canOrder,
    required this.block,
    required this.radiusM,
    required this.platformFee,
    required this.bufferMinutes,
    required this.places,
    required this.orders,
    this.stationName,
    this.walkIn = false,
    this.chargingEndsAt,
  });

  factory FoodForBooking.fromJson(Object? json) {
    final j = Json.of(json);
    return FoodForBooking(
      bookingId: j.str('booking_id'),
      walkIn: j.strOrNull('booking_kind') == 'walk_in',
      chargingEndsAt: j.dateTimeOrNull('charging_ends_at'),
      stationName: j.strOrNull('station_name'),
      readyBy: j.dateTime('ready_by'),
      canOrder: j.boolean('can_order'),
      block: _block(j.strOrNull('block_reason')),
      radiusM: j.integer('radius_m', 1000),
      platformFee: Money(j.integer('platform_fee_paise', 1499)),
      bufferMinutes: j.integer('buffer_minutes', 10),
      places: j.objects('restaurants').map(FoodPlace.fromJson).toList(),
      orders: j.objects('orders').map(CustomerFoodOrder.fromJson).toList(),
    );
  }

  final String bookingId;
  final String? stationName;
  /// Plug-in (walk-in) charging: food is cooked now, while the car charges.
  final bool walkIn;
  final DateTime? chargingEndsAt;

  /// Food is ready by the slot start.
  final DateTime readyBy;
  final bool canOrder;
  final FoodBlock block;
  final int radiusM;
  final Money platformFee;
  final int bufferMinutes;
  final List<FoodPlace> places;
  final List<CustomerFoodOrder> orders;
}

/// A restaurant's menu for one booking.
@immutable
class FoodMenu {
  const FoodMenu({
    required this.place,
    required this.bookingId,
    required this.readyBy,
    required this.canOrder,
    required this.block,
    required this.platformFee,
    required this.bufferMinutes,
    required this.categories,
    required this.items,
    this.walkIn = false,
    this.chargingEndsAt,
    this.here = false,
    this.table,
  });

  /// Ordering at the restaurant itself (dine-in at [FoodHere] table or
  /// takeaway), from the menu opened by its QR.
  factory FoodMenu.here(ScannedRestaurantMenu m, String bookingId, {DateTime? now}) => FoodMenu(
        place: m.place,
        bookingId: bookingId,
        readyBy: now ?? DateTime.now(),
        canOrder: m.canOrderHere,
        block: FoodBlock.none,
        platformFee: m.dineInFee,
        bufferMinutes: 0,
        categories: m.categories,
        items: m.items,
        here: true,
        table: FoodHere.tableOf(bookingId),
      );

  factory FoodMenu.fromJson(Object? json) {
    final j = Json.of(json);
    return FoodMenu(
      place: FoodPlace.fromJson(json),
      bookingId: j.str('booking_id'),
      walkIn: j.strOrNull('booking_kind') == 'walk_in',
      chargingEndsAt: j.dateTimeOrNull('charging_ends_at'),
      readyBy: j.dateTime('ready_by'),
      canOrder: j.boolean('can_order'),
      block: _block(j.strOrNull('block_reason')),
      platformFee: Money(j.integer('platform_fee_paise', 1499)),
      bufferMinutes: j.integer('buffer_minutes', 10),
      categories: j.objects('categories').map(MenuCategory.fromJson).toList(),
      items: j.objects('items').map(MenuItem.fromJson).toList(),
    );
  }

  final FoodPlace place;
  final String bookingId;
  final DateTime readyBy;
  final bool canOrder;
  final FoodBlock block;
  final Money platformFee;
  final int bufferMinutes;
  final List<MenuCategory> categories;
  final List<MenuItem> items;

  /// Plug-in (walk-in) charging: food is cooked now, while the car charges.
  final bool walkIn;
  final DateTime? chargingEndsAt;

  /// Ordered at the restaurant (no booking): cooked as soon as it is
  /// ordered. [table] is the table label for dine-in, null for takeaway.
  final bool here;
  final String? table;

  /// Latest time to order [prepMinutes] of cooking for this slot. Plug-in:
  /// so that it is ready before the charging ends. At the restaurant there
  /// is no limit.
  DateTime orderBy(int prepMinutes) => here
      ? DateTime(9999)
      : walkIn && chargingEndsAt != null
          ? chargingEndsAt!.subtract(Duration(minutes: prepMinutes))
          : readyBy.subtract(Duration(minutes: prepMinutes + bufferMinutes));

  /// When food ordered now would be ready.
  DateTime readyAt(int prepMinutes, DateTime now) {
    if (here) return now.add(Duration(minutes: prepMinutes));
    if (!walkIn) return readyBy;
    final cooked = now.add(Duration(minutes: prepMinutes));
    return cooked.isAfter(readyBy) ? cooked : readyBy;
  }
}

/// The bill for a cart, worked out the same way as the server (which has
/// the final say in create_food_checkout).
@immutable
class FoodBill {
  const FoodBill({required this.subtotal, required this.discount, required this.gst, required this.platformFee});

  factory FoodBill.of({required int subtotalPaise, required double discountPercent, required double gstPercent, required Money platformFee}) {
    final discount = (subtotalPaise * discountPercent / 100).round();
    final gst = ((subtotalPaise - discount) * gstPercent / 100).round();
    return FoodBill(subtotal: Money(subtotalPaise), discount: Money(discount), gst: Money(gst), platformFee: platformFee);
  }

  final Money subtotal;
  final Money discount;
  final Money gst;
  final Money platformFee;

  Money get total => Money(subtotal.paise - discount.paise + gst.paise + platformFee.paise);
}

/// A priced cart kept by the server for 15 minutes while the customer pays.
@immutable
class FoodCheckout {
  const FoodCheckout({
    required this.id,
    required this.bookingId,
    required this.restaurantId,
    required this.status,
    required this.total,
    required this.subtotal,
    required this.discount,
    required this.discountPercent,
    required this.gst,
    required this.gstPercent,
    required this.platformFee,
    required this.readyBy,
    required this.expiresAt,
    this.restaurantName,
    this.foodOrderId,
    this.lastError,
  });

  factory FoodCheckout.fromJson(Object? json) {
    final j = Json.of(json);
    return FoodCheckout(
      id: j.str('id'),
      bookingId: j.strOrNull('booking_id') ?? '',
      restaurantId: j.str('restaurant_id'),
      restaurantName: j.strOrNull('restaurant_name'),
      status: j.strOrNull('status') ?? 'open',
      subtotal: Money(j.integer('food_subtotal_paise', 0)),
      discount: Money(j.integer('discount_paise', 0)),
      discountPercent: j.number('discount_percent', 0),
      gst: Money(j.integer('gst_paise', 0)),
      gstPercent: j.number('gst_percent', 5),
      platformFee: Money(j.integer('platform_fee_paise', 0)),
      total: Money(j.integer('total_paise', 0)),
      readyBy: j.dateTime('ready_by'),
      expiresAt: j.dateTime('expires_at'),
      foodOrderId: j.strOrNull('food_order_id'),
      lastError: j.strOrNull('last_error'),
    );
  }

  final String id;
  final String bookingId;
  final String restaurantId;
  final String? restaurantName;

  /// open | paid | expired | failed
  final String status;
  final Money subtotal;
  final Money discount;
  final double discountPercent;
  final Money gst;
  final double gstPercent;
  final Money platformFee;
  final Money total;
  final DateTime readyBy;
  final DateTime expiresAt;
  final String? foodOrderId;
  final String? lastError;

  bool get paid => status == 'paid' && foodOrderId != null;
}

/// Razorpay order for a food checkout (food-payments create).
@immutable
class FoodPayOrder {
  const FoodPayOrder({required this.orderId, required this.keyId, required this.amount});

  factory FoodPayOrder.fromJson(Map<String, dynamic> json) {
    final j = Json(json);
    return FoodPayOrder(orderId: j.str('order_id'), keyId: j.str('key_id'), amount: Money(j.integer('amount_paise')));
  }

  final String orderId;
  final String keyId;
  final Money amount;
}

/// A food order as its customer sees it: adds the pickup code and the
/// restaurant's address and phone.
@immutable
class CustomerFoodOrder {
  const CustomerFoodOrder({
    required this.order,
    this.pickupCode,
    this.restaurantAddress,
    this.restaurantPhone,
    this.restaurantLat,
    this.restaurantLng,
    this.refundedAt,
  });

  factory CustomerFoodOrder.fromJson(Object? json) {
    final j = Json.of(json);
    final r = j.objectOrNull('restaurant');
    final address = r == null
        ? ''
        : [r.strOrNull('address_line1'), r.strOrNull('address_line2'), r.strOrNull('city')]
            .whereType<String>()
            .where((s) => s.trim().isNotEmpty)
            .join(', ');
    return CustomerFoodOrder(
      order: FoodOrder.fromJson(json),
      pickupCode: j.strOrNull('pickup_code'),
      restaurantAddress: address.isEmpty ? null : address,
      restaurantPhone: r?.strOrNull('contact_phone'),
      restaurantLat: r == null || r['latitude'] == null ? null : r.number('latitude'),
      restaurantLng: r == null || r['longitude'] == null ? null : r.number('longitude'),
      refundedAt: j.dateTimeOrNull('refunded_at'),
    );
  }

  final FoodOrder order;

  /// Shown while the order is open; the restaurant asks for it at pickup.
  final String? pickupCode;
  final String? restaurantAddress;
  final String? restaurantPhone;
  final double? restaurantLat;
  final double? restaurantLng;
  final DateTime? refundedAt;

  String get id => order.id;
  FoodOrderStatus get status => order.status;
  bool get refunding => order.refundStatus == 'pending' || order.refundStatus == 'processing';
}

/// One line in the cart.
@immutable
class CartLine {
  const CartLine({required this.item, required this.quantity});
  final MenuItem item;
  final int quantity;

  CartLine withQuantity(int q) => CartLine(item: item, quantity: q);
}

/// The cart: one booking, one restaurant at a time.
@immutable
class FoodCart {
  const FoodCart({required this.bookingId, required this.restaurantId, required this.restaurantName, this.lines = const {}, this.note = ''});

  final String bookingId;
  final String restaurantId;
  final String restaurantName;

  /// By menu item id.
  final Map<String, CartLine> lines;
  final String note;

  bool get isEmpty => lines.isEmpty;
  int get count => lines.values.fold(0, (s, l) => s + l.quantity);
  int get subtotalPaise => lines.values.fold(0, (s, l) => s + l.item.price.paise * l.quantity);
  int get maxPrepMinutes => lines.values.fold(0, (m, l) => l.item.prepMinutes > m ? l.item.prepMinutes : m);
  int quantityOf(String itemId) => lines[itemId]?.quantity ?? 0;

  FoodCart copyWith({Map<String, CartLine>? lines, String? note}) =>
      FoodCart(bookingId: bookingId, restaurantId: restaurantId, restaurantName: restaurantName, lines: lines ?? this.lines, note: note ?? this.note);
}

/// A charging booking that can order from a restaurant opened by its QR.
class FoodBookingChoice {
  const FoodBookingChoice({required this.id, required this.reference, required this.stationName, required this.walkIn, required this.startAt, required this.endAt});

  factory FoodBookingChoice.fromJson(Json j) => FoodBookingChoice(
        id: j.str('id'),
        reference: j.strOrNull('reference') ?? '',
        stationName: j.strOrNull('station_name') ?? '',
        walkIn: j.strOrNull('kind') == 'walk_in',
        startAt: j.dateTime('start_at'),
        endAt: j.dateTime('end_at'),
      );

  final String id;
  final String reference;
  final String stationName;
  final bool walkIn;
  final DateTime startAt;
  final DateTime endAt;
}

/// A restaurant's menu opened from the QR on its counter: anyone can look;
/// [bookings] are the signed-in customer's charging bookings near it that
/// can order now.
class ScannedRestaurantMenu {
  const ScannedRestaurantMenu({
    required this.place,
    required this.categories,
    required this.items,
    required this.bookings,
    this.tables = const [],
    this.canOrderHere = false,
    this.dineInFee = const Money.zero(),
  });

  factory ScannedRestaurantMenu.fromJson(Object? json) {
    final j = Json.of(json);
    final tables = json is Map && json['tables'] is List ? (json['tables'] as List).whereType<String>().toList() : const <String>[];
    return ScannedRestaurantMenu(
      place: FoodPlace.fromJson(json),
      categories: j.objects('categories').map(MenuCategory.fromJson).toList(),
      items: j.objects('items').map(MenuItem.fromJson).toList(),
      bookings: j.objects('bookings').map(FoodBookingChoice.fromJson).toList(),
      tables: tables,
      canOrderHere: j.boolean('can_order_here', false),
      dineInFee: Money(j.integer('dine_in_fee_paise', 0)),
    );
  }

  final FoodPlace place;
  final List<MenuCategory> categories;
  final List<MenuItem> items;
  final List<FoodBookingChoice> bookings;

  /// The restaurant's tables ("Table 1" ...); empty when it has none set.
  final List<String> tables;

  /// Taking orders and open right now (dine-in / takeaway).
  final bool canOrderHere;

  /// Platform fee on orders placed at the restaurant (none for now).
  final Money dineInFee;
}

/// Orders placed at the restaurant itself reuse the booking food screens
/// with a stand-in for the booking id: "takeaway" or "table~Table 4".
abstract final class FoodHere {
  static const takeaway = 'takeaway';
  static const _table = 'table~';

  static String table(String label) => '$_table$label';
  static bool isHere(String id) => id == takeaway || id.startsWith(_table);
  static String? tableOf(String id) => id.startsWith(_table) ? id.substring(_table.length) : null;

  /// For a route path segment ("Table 4" has a space).
  static String segment(String id) => Uri.encodeComponent(id);
}
