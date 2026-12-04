/// Restaurants and food pre-orders. Mirrors
/// supabase/migrations/20261128000400_restaurants.sql.
library;

import 'package:meta/meta.dart';

import 'enums.dart';
import 'json.dart';
import 'money.dart';

T _wire<T extends WireEnum>(List<T> values, String? wire, T fallback) {
  for (final v in values) {
    if (v.wire == wire) return v;
  }
  return fallback;
}

/// incomplete -> pending_verification (automatic at 100%) -> verified.
enum RestaurantStatus with WireEnum {
  incomplete('incomplete', 'Profile incomplete'),
  pendingVerification('pending_verification', 'Waiting for verification'),
  verified('verified', 'Verified'),
  rejected('rejected', 'Needs changes'),
  suspended('suspended', 'Suspended'),
  deactivated('deactivated', 'Closed');

  const RestaurantStatus(this.wire, this.label);
  @override
  final String wire;
  @override
  final String label;

  static RestaurantStatus parse(String? wire) => _wire(values, wire, incomplete);
}

enum FoodOrderStatus with WireEnum {
  placed('placed', 'New'),
  accepted('accepted', 'Accepted'),
  preparing('preparing', 'Preparing'),
  ready('ready', 'Ready'),
  pickedUp('picked_up', 'Picked up'),
  rejected('rejected', 'Rejected'),
  autoCancelled('auto_cancelled', 'Auto-cancelled'),
  noShow('no_show', 'No-show');

  const FoodOrderStatus(this.wire, this.label);
  @override
  final String wire;
  @override
  final String label;

  bool get isOpen => this == placed || this == accepted || this == preparing || this == ready;

  static FoodOrderStatus parse(String? wire) => _wire(values, wire, placed);
}

enum FoodItemType with WireEnum {
  veg('veg', 'Veg'),
  egg('egg', 'Egg'),
  nonVeg('non_veg', 'Non-veg');

  const FoodItemType(this.wire, this.label);
  @override
  final String wire;
  @override
  final String label;

  static FoodItemType parse(String? wire) => _wire(values, wire, veg);
}

/// One line of the profile score (weights add up to 100).
@immutable
class ProfileItem {
  const ProfileItem({required this.key, required this.label, required this.weight, required this.done});

  factory ProfileItem.fromJson(Object? json) {
    final j = Json.of(json);
    return ProfileItem(key: j.str('key'), label: j.str('label'), weight: j.integer('weight', 0), done: j.boolean('done'));
  }

  final String key;
  final String label;
  final int weight;
  final bool done;
}

@immutable
class ProfileCompletion {
  const ProfileCompletion({required this.score, this.missing = const [], this.items = const []});

  factory ProfileCompletion.fromJson(Object? json) {
    if (json == null) return const ProfileCompletion(score: 0);
    final j = Json.of(json);
    return ProfileCompletion(
      score: j.integer('score', 0),
      missing: j.strings('missing'),
      items: j.objects('items').map(ProfileItem.fromJson).toList(),
    );
  }

  final int score;
  final List<String> missing;
  final List<ProfileItem> items;

  bool get isComplete => score >= 100;
}

@immutable
class RestaurantHours {
  const RestaurantHours({required this.weekday, required this.opensAt, required this.closesAt});

  factory RestaurantHours.fromJson(Object? json) {
    final j = Json.of(json);
    return RestaurantHours(weekday: j.integer('weekday'), opensAt: j.str('opens_at'), closesAt: j.str('closes_at'));
  }

  /// 0 = Sunday ... 6 = Saturday.
  final int weekday;

  /// 'HH:MM'.
  final String opensAt;
  final String closesAt;

  static const dayNames = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];

  Map<String, dynamic> toJson() => {'weekday': weekday, 'opens_at': opensAt, 'closes_at': closesAt};
}

@immutable
class RestaurantDocument {
  const RestaurantDocument({
    required this.id,
    required this.docType,
    required this.storageBucket,
    required this.storagePath,
    required this.reviewStatus,
    this.fileName,
    this.reviewNote,
    this.createdAt,
  });

  factory RestaurantDocument.fromJson(Object? json) {
    final j = Json.of(json);
    return RestaurantDocument(
      id: j.str('id'),
      docType: j.str('doc_type'),
      storageBucket: j.strOrNull('storage_bucket') ?? 'restaurant-documents',
      storagePath: j.str('storage_path'),
      fileName: j.strOrNull('file_name'),
      reviewStatus: j.strOrNull('review_status') ?? 'pending',
      reviewNote: j.strOrNull('review_note'),
      createdAt: j.dateTimeOrNull('created_at'),
    );
  }

  static const types = <String, String>{
    'fssai_certificate': 'FSSAI certificate',
    'shop_photo': 'Shop front photo',
    'kitchen_photo': 'Kitchen photo',
    'other': 'Other document',
  };

  final String id;
  final String docType;
  final String storageBucket;
  final String storagePath;
  final String? fileName;
  final String reviewStatus;
  final String? reviewNote;
  final DateTime? createdAt;

  String get label => types[docType] ?? docType;
}

/// Payout details as everyone except the owner's edit form sees them.
@immutable
class RestaurantPayout {
  const RestaurantPayout({required this.method, required this.accountHolder, this.accountLast4, this.ifsc, this.upiMasked, this.updatedAt});

  factory RestaurantPayout.fromJson(Object? json) {
    final j = Json.of(json);
    return RestaurantPayout(
      method: j.str('method'),
      accountHolder: j.strOrNull('account_holder') ?? '',
      accountLast4: j.strOrNull('account_last4'),
      ifsc: j.strOrNull('ifsc'),
      upiMasked: j.strOrNull('upi_masked'),
      updatedAt: j.dateTimeOrNull('updated_at'),
    );
  }

  /// 'bank' or 'upi'.
  final String method;
  final String accountHolder;
  final String? accountLast4;
  final String? ifsc;
  final String? upiMasked;
  final DateTime? updatedAt;

  String get summary => method == 'upi' ? 'UPI ${upiMasked ?? ''}' : 'Bank ••••${accountLast4 ?? ''} · ${ifsc ?? ''}';
}

@immutable
class MenuCategory {
  const MenuCategory({required this.id, required this.name, this.sortOrder = 0});

  factory MenuCategory.fromJson(Object? json) {
    final j = Json.of(json);
    return MenuCategory(id: j.str('id'), name: j.str('name'), sortOrder: j.integer('sort_order', 0));
  }

  final String id;
  final String name;
  final int sortOrder;
}

@immutable
class MenuItem {
  const MenuItem({
    required this.id,
    required this.name,
    required this.price,
    required this.itemType,
    required this.prepMinutes,
    required this.isAvailable,
    this.categoryId,
    this.description,
    this.photoPath,
    this.sortOrder = 0,
  });

  factory MenuItem.fromJson(Object? json) {
    final j = Json.of(json);
    return MenuItem(
      id: j.str('id'),
      categoryId: j.strOrNull('category_id'),
      name: j.str('name'),
      description: j.strOrNull('description'),
      price: Money(j.integer('price_paise', 0)),
      itemType: FoodItemType.parse(j.strOrNull('item_type')),
      prepMinutes: j.integer('prep_minutes', 15),
      photoPath: j.strOrNull('photo_path'),
      isAvailable: j.boolean('is_available', true),
      sortOrder: j.integer('sort_order', 0),
    );
  }

  final String id;
  final String? categoryId;
  final String name;
  final String? description;

  /// Before GST.
  final Money price;
  final FoodItemType itemType;
  final int prepMinutes;
  final String? photoPath;
  final bool isAvailable;
  final int sortOrder;
}

@immutable
class RestaurantMenu {
  const RestaurantMenu({this.categories = const [], this.items = const []});

  factory RestaurantMenu.fromJson(Object? json) {
    if (json == null) return const RestaurantMenu();
    final j = Json.of(json);
    return RestaurantMenu(
      categories: j.objects('categories').map(MenuCategory.fromJson).toList(),
      items: j.objects('items').map(MenuItem.fromJson).toList(),
    );
  }

  final List<MenuCategory> categories;
  final List<MenuItem> items;

  List<MenuItem> itemsIn(String? categoryId) => items.where((i) => i.categoryId == categoryId).toList();
}

/// Last 30 days, from restaurant_stats_json.
@immutable
class RestaurantStats {
  const RestaurantStats({
    this.orders = 0,
    this.keptOrders = 0,
    this.foodValue = const Money.zero(),
    this.platformFees = const Money.zero(),
    this.missed = 0,
    this.noShows = 0,
    this.owed = const Money.zero(),
  });

  factory RestaurantStats.fromJson(Object? json) {
    if (json == null) return const RestaurantStats();
    final j = Json.of(json);
    return RestaurantStats(
      orders: j.integer('orders', 0),
      keptOrders: j.integer('kept_orders', 0),
      foodValue: Money(j.integer('food_value_paise', 0)),
      platformFees: Money(j.integer('platform_fee_paise', 0)),
      missed: j.integer('missed', 0),
      noShows: j.integer('no_shows', 0),
      owed: Money(j.integer('owed_paise', 0)),
    );
  }

  final int orders;
  final int keptOrders;
  final Money foodValue;
  final Money platformFees;

  /// Rejected or not accepted in 10 minutes.
  final int missed;
  final int noShows;

  /// Payout not yet sent for kept orders.
  final Money owed;
}

@immutable
class NearbyStation {
  const NearbyStation({required this.id, required this.name, required this.distanceM});

  factory NearbyStation.fromJson(Object? json) {
    final j = Json.of(json);
    return NearbyStation(id: j.str('id'), name: j.str('name'), distanceM: j.integer('distance_m', 0));
  }

  final String id;
  final String name;
  final int distanceM;

  String get distanceLabel => distanceM < 1000 ? '$distanceM m' : '${(distanceM / 1000).toStringAsFixed(1)} km';
}

@immutable
class Restaurant {
  const Restaurant({
    required this.id,
    required this.businessId,
    required this.name,
    required this.status,
    required this.completion,
    this.businessName,
    this.cuisine,
    this.description,
    this.contactPhone,
    this.addressLine1,
    this.addressLine2,
    this.city,
    this.district,
    this.state,
    this.postalCode,
    this.latitude,
    this.longitude,
    this.fssaiNumber,
    this.gstPercent = 5,
    this.acceptingOrders = true,
    this.statusReason,
    this.submittedAt,
    this.verifiedAt,
    this.discountPercent = 0,
    this.discountNote,
    this.discountValidUntil,
    this.discountNowPercent = 0,
    this.avgRating,
    this.ratingCount = 0,
    this.hours = const [],
    this.documents = const [],
    this.payout,
    this.menu,
    this.stats,
    this.ownerName,
    this.ownerEmail,
    this.ownerPhone,
    this.nearestStations = const [],
    this.menuItemCount,
  });

  factory Restaurant.fromJson(Object? json) {
    final j = Json.of(json);
    final owner = j.objectOrNull('owner');
    final nearest = j.objectOrNull('nearest_station');
    final menu = j['menu'] == null ? null : RestaurantMenu.fromJson(j['menu']);
    final completion = j['completion'] != null
        ? ProfileCompletion.fromJson(j['completion'])
        : ProfileCompletion(score: j.integer('profile_score', 0), missing: j.strings('missing_items'));
    return Restaurant(
      id: j.str('id'),
      businessId: j.str('business_id'),
      businessName: j.strOrNull('business_name'),
      name: j.str('name'),
      cuisine: j.strOrNull('cuisine'),
      description: j.strOrNull('description'),
      contactPhone: j.strOrNull('contact_phone'),
      addressLine1: j.strOrNull('address_line1'),
      addressLine2: j.strOrNull('address_line2'),
      city: j.strOrNull('city'),
      district: j.strOrNull('district'),
      state: j.strOrNull('state'),
      postalCode: j.strOrNull('postal_code'),
      latitude: j['latitude'] == null ? null : j.number('latitude'),
      longitude: j['longitude'] == null ? null : j.number('longitude'),
      fssaiNumber: j.strOrNull('fssai_number'),
      gstPercent: j.number('gst_percent', 5),
      acceptingOrders: j.boolean('accepting_orders', true),
      status: RestaurantStatus.parse(j.strOrNull('status')),
      statusReason: j.strOrNull('status_reason'),
      submittedAt: j.dateTimeOrNull('submitted_at'),
      verifiedAt: j.dateTimeOrNull('verified_at'),
      discountPercent: j.number('customer_discount_percent', 0),
      discountNote: j.strOrNull('discount_note'),
      discountValidUntil: j.dateOrNull('discount_valid_until'),
      discountNowPercent: j.number('discount_now_percent', 0),
      avgRating: j['avg_rating'] == null ? null : j.number('avg_rating'),
      ratingCount: j.integer('rating_count', 0),
      completion: completion,
      hours: j.objects('hours').map(RestaurantHours.fromJson).toList(),
      documents: j.objects('documents').map(RestaurantDocument.fromJson).toList(),
      payout: j['payout'] == null ? null : RestaurantPayout.fromJson(j['payout']),
      menu: menu,
      stats: j['stats'] == null ? null : RestaurantStats.fromJson(j['stats']),
      ownerName: owner?.strOrNull('owner_name') ?? owner?.strOrNull('legal_name'),
      ownerEmail: owner?.strOrNull('email') ?? j.strOrNull('owner_email'),
      ownerPhone: owner?.strOrNull('phone'),
      nearestStations: j['nearest_stations'] is List
          ? j.objects('nearest_stations').map(NearbyStation.fromJson).toList()
          : nearest == null
              ? const []
              : [NearbyStation.fromJson(nearest.map)],
      menuItemCount: j.intOrNull('menu_item_count') ?? menu?.items.length,
    );
  }

  final String id;
  final String businessId;
  final String? businessName;
  final String name;
  final String? cuisine;
  final String? description;
  final String? contactPhone;
  final String? addressLine1;
  final String? addressLine2;
  final String? city;
  final String? district;
  final String? state;
  final String? postalCode;
  final double? latitude;
  final double? longitude;
  final String? fssaiNumber;
  final double gstPercent;
  final bool acceptingOrders;
  final RestaurantStatus status;
  final String? statusReason;
  final DateTime? submittedAt;
  final DateTime? verifiedAt;

  /// Set by admin only. [discountNowPercent] is 0 once it has expired.
  final double discountPercent;
  final String? discountNote;
  final DateTime? discountValidUntil;
  final double discountNowPercent;
  final double? avgRating;
  final int ratingCount;
  final ProfileCompletion completion;
  final List<RestaurantHours> hours;
  final List<RestaurantDocument> documents;
  final RestaurantPayout? payout;
  final RestaurantMenu? menu;
  final RestaurantStats? stats;
  final String? ownerName;
  final String? ownerEmail;
  final String? ownerPhone;
  final List<NearbyStation> nearestStations;
  final int? menuItemCount;

  bool get isActive => status == RestaurantStatus.verified;

  String get address => [addressLine1, addressLine2, city, district, state, postalCode]
      .where((s) => s != null && s.trim().isNotEmpty)
      .join(', ');

  RestaurantDocument? document(String type) {
    for (final d in documents) {
      if (d.docType == type) return d;
    }
    return null;
  }

  /// The fields save_restaurant takes, so a form can change a few and send all.
  Map<String, dynamic> toInput() => {
        'name': name,
        'cuisine': cuisine,
        'description': description,
        'contact_phone': contactPhone,
        'address_line1': addressLine1,
        'address_line2': addressLine2,
        'city': city,
        'district': district,
        'state': state,
        'postal_code': postalCode,
        'latitude': latitude,
        'longitude': longitude,
        'fssai_number': fssaiNumber,
        'gst_percent': gstPercent,
      };
}

@immutable
class FoodOrderItem {
  const FoodOrderItem({required this.name, required this.itemType, required this.price, required this.quantity, required this.prepMinutes});

  factory FoodOrderItem.fromJson(Object? json) {
    final j = Json.of(json);
    return FoodOrderItem(
      name: j.str('name'),
      itemType: FoodItemType.parse(j.strOrNull('item_type')),
      price: Money(j.integer('price_paise', 0)),
      quantity: j.integer('quantity', 1),
      prepMinutes: j.integer('prep_minutes', 15),
    );
  }

  final String name;
  final FoodItemType itemType;
  final Money price;
  final int quantity;
  final int prepMinutes;

  Money get lineTotal => Money(price.paise * quantity);
}

@immutable
class FoodOrderEvent {
  const FoodOrderEvent({required this.to, required this.at, this.from, this.note});

  factory FoodOrderEvent.fromJson(Object? json) {
    final j = Json.of(json);
    return FoodOrderEvent(
      from: j['from'] == null ? null : FoodOrderStatus.parse(j.strOrNull('from')),
      to: FoodOrderStatus.parse(j.strOrNull('to')),
      note: j.strOrNull('note'),
      at: j.dateTime('at'),
    );
  }

  final FoodOrderStatus? from;
  final FoodOrderStatus to;
  final String? note;
  final DateTime at;
}

@immutable
class FoodOrder {
  const FoodOrder({
    required this.id,
    required this.orderNo,
    required this.restaurantId,
    required this.status,
    required this.readyBy,
    required this.acceptBy,
    required this.foodSubtotal,
    required this.discount,
    required this.gst,
    required this.platformFee,
    required this.restaurantPayout,
    required this.total,
    required this.createdAt,
    this.restaurantName,
    this.bookingId,
    this.orderType = 'booking',
    this.tableLabel,
    this.bookingWalkIn = false,
    this.customerFirstName,
    this.note,
    this.discountPercent = 0,
    this.gstPercent = 5,
    this.refundStatus = 'none',
    this.acceptedAt,
    this.readyAt,
    this.pickedUpAt,
    this.closedAt,
    this.closeReason,
    this.startCookingAt,
    this.stationName,
    this.slotStart,
    this.slotEnd,
    this.items = const [],
    this.events = const [],
  });

  factory FoodOrder.fromJson(Object? json) {
    final j = Json.of(json);
    final booking = j.objectOrNull('booking');
    return FoodOrder(
      id: j.str('id'),
      orderNo: j.str('order_no'),
      restaurantId: j.str('restaurant_id'),
      restaurantName: j.strOrNull('restaurant_name'),
      bookingId: j.strOrNull('booking_id'),
      orderType: j.strOrNull('order_type') ?? 'booking',
      tableLabel: j.strOrNull('table_label'),
      bookingWalkIn: booking?.strOrNull('kind') == 'walk_in',
      customerFirstName: j.strOrNull('customer_first_name'),
      status: FoodOrderStatus.parse(j.strOrNull('status')),
      note: j.strOrNull('note'),
      readyBy: j.dateTime('ready_by'),
      acceptBy: j.dateTime('accept_by'),
      foodSubtotal: Money(j.integer('food_subtotal_paise', 0)),
      discountPercent: j.number('discount_percent', 0),
      discount: Money(j.integer('discount_paise', 0)),
      gstPercent: j.number('gst_percent', 5),
      gst: Money(j.integer('gst_paise', 0)),
      platformFee: Money(j.integer('platform_fee_paise', 0)),
      restaurantPayout: Money(j.integer('restaurant_payout_paise', 0)),
      total: Money(j.integer('total_paise', 0)),
      refundStatus: j.strOrNull('refund_status') ?? 'none',
      acceptedAt: j.dateTimeOrNull('accepted_at'),
      readyAt: j.dateTimeOrNull('ready_at'),
      pickedUpAt: j.dateTimeOrNull('picked_up_at'),
      closedAt: j.dateTimeOrNull('closed_at'),
      closeReason: j.strOrNull('close_reason'),
      createdAt: j.dateTime('created_at'),
      startCookingAt: j.dateTimeOrNull('start_cooking_at'),
      stationName: booking?.strOrNull('station_name'),
      slotStart: booking?.dateTimeOrNull('slot_start'),
      slotEnd: booking?.dateTimeOrNull('slot_end'),
      items: j.objects('items').map(FoodOrderItem.fromJson).toList(),
      events: j.objects('events').map(FoodOrderEvent.fromJson).toList(),
    );
  }

  final String id;
  final String orderNo;
  final String restaurantId;
  final String? restaurantName;
  final String? bookingId;

  /// 'booking' (food for a charging booking), 'dine_in' (ordered at a
  /// table, [tableLabel] set) or 'takeaway' (ordered at the counter).
  final String orderType;
  final String? tableLabel;

  /// Food for Plug-in (walk-in) charging: cooked now, no slot to plan for.
  final bool bookingWalkIn;
  final String? customerFirstName;
  final FoodOrderStatus status;

  bool get dineIn => orderType == 'dine_in';
  bool get takeaway => orderType == 'takeaway';

  /// Ordered at the restaurant itself, without a charging booking.
  bool get atRestaurant => dineIn || takeaway;
  final String? note;

  /// Food must be ready by this time (the charging slot start).
  final DateTime readyBy;

  /// Accept before this or the order auto-cancels with a full refund.
  final DateTime acceptBy;
  final Money foodSubtotal;
  final double discountPercent;
  final Money discount;
  final double gstPercent;
  final Money gst;
  final Money platformFee;

  /// What the restaurant gets: food after discount + GST.
  final Money restaurantPayout;

  /// What the customer paid.
  final Money total;
  final String refundStatus;
  final DateTime? acceptedAt;
  final DateTime? readyAt;
  final DateTime? pickedUpAt;
  final DateTime? closedAt;
  final String? closeReason;
  final DateTime createdAt;
  final DateTime? startCookingAt;
  final String? stationName;
  final DateTime? slotStart;
  final DateTime? slotEnd;
  final List<FoodOrderItem> items;
  final List<FoodOrderEvent> events;

  int get itemCount => items.fold(0, (s, i) => s + i.quantity);
  String get itemSummary => items.map((i) => '${i.quantity} × ${i.name}').join(', ');
}

/// A page of admin_list_restaurant_orders.
@immutable
class FoodOrderPage {
  const FoodOrderPage({required this.total, required this.rows});

  factory FoodOrderPage.fromJson(Object? json) {
    final j = Json.of(json);
    return FoodOrderPage(total: j.integer('total', 0), rows: j.objects('rows').map(FoodOrder.fromJson).toList());
  }

  final int total;
  final List<FoodOrder> rows;
}
