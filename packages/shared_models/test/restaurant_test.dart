import 'package:shared_models/shared_models.dart';
import 'package:test/test.dart';

void main() {
  test('restaurant_json parses with score, hours, masked payout and discount', () {
    final r = Restaurant.fromJson({
      'id': 'r1',
      'business_id': 'b1',
      'business_name': 'Food Co',
      'name': 'Annapurna Tiffin',
      'status': 'pending_verification',
      'gst_percent': 5,
      'accepting_orders': true,
      'customer_discount_percent': 10,
      'discount_now_percent': 10,
      'discount_valid_until': '2027-01-31',
      'latitude': 17.44,
      'longitude': 78.35,
      'completion': {
        'score': 95,
        'missing': ['kitchen_photo'],
        'items': [
          {'key': 'basic', 'label': 'Name, cuisine and phone', 'weight': 10, 'done': true},
          {'key': 'kitchen_photo', 'label': 'Kitchen photo', 'weight': 5, 'done': false},
        ],
      },
      'hours': [
        {'weekday': 1, 'opens_at': '08:00', 'closes_at': '22:00'},
      ],
      'documents': [
        {'id': 'd1', 'doc_type': 'shop_photo', 'storage_bucket': 'restaurant-media', 'storage_path': 'b1/r1/x.jpg', 'review_status': 'pending'},
      ],
      'payout': {'method': 'bank', 'account_holder': 'A Foods', 'account_last4': '9012', 'ifsc': 'SBIN0001234'},
      'menu': {
        'categories': [
          {'id': 'c1', 'name': 'Tiffins', 'sort_order': 1},
        ],
        'items': [
          {'id': 'i1', 'category_id': 'c1', 'name': 'Idli', 'price_paise': 6000, 'item_type': 'veg', 'prep_minutes': 10, 'is_available': true},
        ],
      },
      'stats': {'orders': 2, 'kept_orders': 1, 'food_value_paise': 18000, 'platform_fee_paise': 1499, 'missed': 1, 'owed_paise': 18900},
      'nearest_stations': [
        {'id': 's1', 'name': 'JPT Station', 'distance_m': 600},
      ],
    });
    expect(r.status, RestaurantStatus.pendingVerification);
    expect(r.completion.score, 95);
    expect(r.completion.isComplete, isFalse);
    expect(r.discountNowPercent, 10);
    expect(r.discountValidUntil, DateTime(2027, 1, 31));
    expect(r.payout!.summary, contains('9012'));
    expect(r.document('shop_photo')!.storageBucket, 'restaurant-media');
    expect(r.menu!.itemsIn('c1').single.price, const Money(6000));
    expect(r.stats!.owed, const Money(18900));
    expect(r.nearestStations.single.distanceLabel, '600 m');
  });

  test('admin list row uses profile_score and nearest_station', () {
    final r = Restaurant.fromJson({
      'id': 'r1',
      'business_id': 'b1',
      'name': 'Spice Route',
      'status': 'incomplete',
      'profile_score': 40,
      'missing_items': ['payout'],
      'menu_item_count': 2,
      'nearest_station': {'id': 's1', 'name': 'JPT', 'distance_m': 1500},
    });
    expect(r.completion.score, 40);
    expect(r.menuItemCount, 2);
    expect(r.nearestStations.single.distanceLabel, '1.5 km');
  });

  test('food order parses money, booking slot and events', () {
    final o = FoodOrder.fromJson({
      'id': 'o1',
      'order_no': 'FD-1001',
      'restaurant_id': 'r1',
      'status': 'ready',
      'ready_by': '2026-11-28T13:00:00Z',
      'accept_by': '2026-11-28T12:10:00Z',
      'created_at': '2026-11-28T12:00:00Z',
      'food_subtotal_paise': 20000,
      'discount_percent': 10,
      'discount_paise': 2000,
      'gst_percent': 5,
      'gst_paise': 900,
      'platform_fee_paise': 1499,
      'restaurant_payout_paise': 18900,
      'total_paise': 20399,
      'booking': {'station_name': 'JPT', 'slot_start': '2026-11-28T13:00:00Z', 'slot_end': '2026-11-28T13:30:00Z'},
      'items': [
        {'name': 'Dosa', 'item_type': 'veg', 'price_paise': 9000, 'quantity': 2, 'prep_minutes': 10},
      ],
      'events': [
        {'from': 'placed', 'to': 'accepted', 'at': '2026-11-28T12:02:00Z'},
      ],
    });
    expect(o.status, FoodOrderStatus.ready);
    expect(o.status.isOpen, isTrue);
    expect(o.total, const Money(20399));
    expect(o.itemSummary, '2 × Dosa');
    expect(o.items.single.lineTotal, const Money(18000));
    expect(o.stationName, 'JPT');
    expect(o.events.single.to, FoodOrderStatus.accepted);
  });

  test('restaurant staff role and permissions', () {
    final a = BusinessAccess.fromJson({
      'business_id': 'b1',
      'business_name': 'Food Co',
      'business_status': 'active',
      'member_id': 'm1',
      'role': 'restaurant_staff',
      'permissions': ['food.orders', 'menu.stock'],
      'station_ids': [],
      'capabilities': ['restaurant'],
      'restaurant_ids': ['r1'],
    });
    expect(a.role, BusinessMemberRole.restaurantStaff);
    expect(a.showsRestaurant, isTrue);
    expect(a.showsCharging, isFalse);
    expect(a.canRestaurant(BusinessPermission.foodOrders, restaurantId: 'r1'), isTrue);
    expect(a.canRestaurant(BusinessPermission.foodOrders, restaurantId: 'r2'), isFalse);
    expect(a.canRestaurant(BusinessPermission.restaurantEdit, restaurantId: 'r1'), isFalse);
    expect(BusinessPermission.stationPermissions.contains(BusinessPermission.foodOrders), isFalse);
  });
}
