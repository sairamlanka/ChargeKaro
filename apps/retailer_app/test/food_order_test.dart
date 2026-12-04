import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:retailer_app/data/food_models.dart';
import 'package:retailer_app/data/local_store.dart';
import 'package:retailer_app/data/models.dart';
import 'package:retailer_app/state/providers.dart';
import 'package:retailer_app/ui/bookings/bookings_screen.dart';
import 'package:retailer_app/ui/food/food_cart_screen.dart';
import 'package:retailer_app/ui/food/food_menu_screen.dart';
import 'package:retailer_app/ui/food/food_order_screen.dart';
import 'package:retailer_app/ui/food/food_places_screen.dart';
import 'package:shared_models/shared_models.dart';

import 'support.dart';

final _readyBy = DateTime.now().add(const Duration(hours: 2)).toUtc();

Map<String, Object?> _place({String id = 'r1', bool openNow = true}) => {
      'id': id,
      'name': 'Annapurna Tiffin',
      'cuisine': 'South Indian',
      'address_line1': '12 Station Road',
      'city': 'Bengaluru',
      'latitude': 12.975,
      'longitude': 77.596,
      'distance_m': 420,
      'discount_percent': 10,
      'gst_percent': 5,
      'open_now': openNow,
      'open_at_slot': true,
      'opens_next': '08:00',
      'accepting_orders': true,
      'min_prep_minutes': 10,
      'item_count': 2,
      'veg_only': false,
    };

final _menu = {
  ..._place(),
  'booking_id': 'b1',
  'station_name': 'Test Station',
  'ready_by': _readyBy.toIso8601String(),
  'can_order': true,
  'platform_fee_paise': 1499,
  'buffer_minutes': 10,
  'categories': [
    {'id': 'c1', 'name': 'Breakfast'},
  ],
  'items': [
    {'id': 'i1', 'category_id': 'c1', 'name': 'Idli', 'price_paise': 6000, 'item_type': 'veg', 'prep_minutes': 10, 'is_available': true},
    {'id': 'i2', 'category_id': 'c1', 'name': 'Egg dosa', 'price_paise': 9000, 'item_type': 'egg', 'prep_minutes': 20, 'is_available': true},
    {'id': 'i3', 'category_id': null, 'name': 'Filter coffee', 'price_paise': 3000, 'item_type': 'veg', 'prep_minutes': 5, 'is_available': false},
  ],
};

Map<String, Object?> _order({String status = 'placed'}) => {
      'id': 'o1',
      'order_no': 'FD-1001',
      'restaurant_id': 'r1',
      'restaurant_name': 'Annapurna Tiffin',
      'booking_id': 'b1',
      'status': status,
      'ready_by': _readyBy.toIso8601String(),
      'accept_by': DateTime.now().add(const Duration(minutes: 10)).toUtc().toIso8601String(),
      'food_subtotal_paise': 12000,
      'discount_percent': 10,
      'discount_paise': 1200,
      'gst_percent': 5,
      'gst_paise': 540,
      'platform_fee_paise': 1499,
      'restaurant_payout_paise': 11340,
      'total_paise': 12839,
      'refund_status': status == 'rejected' ? 'pending' : 'none',
      'close_reason': status == 'rejected' ? 'Out of batter' : null,
      'created_at': DateTime.now().toUtc().toIso8601String(),
      'pickup_code': status == 'rejected' ? null : '4821',
      'booking': {'station_name': 'Test Station', 'slot_start': _readyBy.toIso8601String()},
      'restaurant': {'name': 'Annapurna Tiffin', 'address_line1': '12 Station Road', 'city': 'Bengaluru', 'contact_phone': '+919876543210'},
      'items': [
        {'name': 'Idli', 'item_type': 'veg', 'price_paise': 6000, 'quantity': 2, 'prep_minutes': 10},
      ],
      'events': [
        {'from': null, 'to': 'placed', 'at': DateTime.now().toUtc().toIso8601String()},
      ],
    };

void main() {
  late LocalStore store;
  setUp(() async => store = await LocalStore.memory());
  setUpAll(() => registerFallbackValue(const FoodCart(bookingId: 'x', restaurantId: 'x', restaurantName: 'x')));

  GoRouter router(String start) => GoRouter(initialLocation: start, routes: [
        GoRoute(path: '/food/b/:b', builder: (_, s) => FoodPlacesScreen(bookingId: s.pathParameters['b']!)),
        GoRoute(path: '/food/b/:b/r/:r', builder: (_, s) => FoodMenuScreen(bookingId: s.pathParameters['b']!, restaurantId: s.pathParameters['r']!)),
        GoRoute(path: '/food/b/:b/r/:r/cart', builder: (_, s) => FoodCartScreen(bookingId: s.pathParameters['b']!, restaurantId: s.pathParameters['r']!)),
        GoRoute(path: '/food-orders/:id', builder: (_, s) => FoodOrderScreen(orderId: s.pathParameters['id']!, justPlaced: s.uri.queryParameters['new'] == '1')),
        GoRoute(path: '/bookings', builder: (_, _) => const BookingsScreen()),
        GoRoute(path: '/booking/:id', builder: (_, s) => Text('booking ${s.pathParameters['id']}')),
      ]);

  MockRepo repo({String orderStatus = 'placed'}) {
    final r = mockRepo(userId: 'c1', phone: '+919876543210');
    when(() => r.foodForBooking('b1')).thenAnswer((_) async => FoodForBooking.fromJson({
          'booking_id': 'b1',
          'station_name': 'Test Station',
          'ready_by': _readyBy.toIso8601String(),
          'can_order': true,
          'radius_m': 1000,
          'platform_fee_paise': 1499,
          'buffer_minutes': 10,
          'restaurants': [_place(), _place(id: 'r2', openNow: false)],
          'orders': [],
        }));
    when(() => r.foodMenu('b1', 'r1')).thenAnswer((_) async => FoodMenu.fromJson(_menu));
    when(() => r.foodPhotoUrl(any())).thenReturn('https://example.invalid/x.jpg');
    when(() => r.createFoodCheckout(any())).thenAnswer((_) async => FoodCheckout.fromJson({
          'id': 'ck1',
          'booking_id': 'b1',
          'restaurant_id': 'r1',
          'status': 'open',
          'food_subtotal_paise': 12000,
          'discount_paise': 1200,
          'discount_percent': 10,
          'gst_paise': 540,
          'gst_percent': 5,
          'platform_fee_paise': 1499,
          'total_paise': 12839,
          'ready_by': _readyBy.toIso8601String(),
          'expires_at': DateTime.now().add(const Duration(minutes: 15)).toUtc().toIso8601String(),
        }));
    when(() => r.devMockFoodPayment('ck1', success: true)).thenAnswer((_) async {});
    when(() => r.foodCheckout('ck1')).thenAnswer((_) async => FoodCheckout.fromJson({
          'id': 'ck1',
          'booking_id': 'b1',
          'restaurant_id': 'r1',
          'status': 'paid',
          'food_order_id': 'o1',
          'total_paise': 12839,
          'ready_by': _readyBy.toIso8601String(),
          'expires_at': DateTime.now().add(const Duration(minutes: 15)).toUtc().toIso8601String(),
        }));
    when(() => r.myBookings()).thenAnswer((_) async => const <CustomerBooking>[]);
    when(() => r.myFoodOrders()).thenAnswer((_) async => [CustomerFoodOrder.fromJson(_order())]);
    when(() => r.myFoodOrder('o1')).thenAnswer((_) async => CustomerFoodOrder.fromJson(_order(status: orderStatus)));
    return r;
  }

  Future<void> pump(WidgetTester t, String start, MockRepo r) async {
    t.view.physicalSize = const Size(800, 1800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(harness(
      store: store,
      router: router(start),
      mockPayments: true,
      overrides: [
        retailRepositoryProvider.overrideWithValue(r),
        customerIdProvider.overrideWith((ref) => Stream.value('c1')),
      ],
    ));
    await settle(t);
  }

  testWidgets('restaurants near the station: deal, distance, closed one says when it opens', (t) async {
    await pump(t, '/food/b/b1', repo());
    expect(find.text('Annapurna Tiffin'), findsNWidgets(2));
    expect(find.text('10% off with ChargeKaro'), findsNWidgets(2));
    expect(find.text('420 m'), findsNWidgets(2));
    expect(find.text('Closed now · opens at 08:00'), findsOneWidget);
  });

  testWidgets('menu → cart with count edit → bill with deal, GST and fee → mock pay → order with pickup code', (t) async {
    final r = repo();
    await pump(t, '/food/b/b1/r/r1', r);
    expect(find.text('Breakfast'), findsOneWidget);
    expect(find.text('Not available right now'), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('food-add-i1')));
    await settle(t);
    await t.tap(find.byKey(const ValueKey('qty-i1-plus')));
    await settle(t);
    expect(find.textContaining('2 items · ₹120.00'), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('food-view-cart')));
    await settle(t);
    expect(find.text('Cart & pay'), findsOneWidget);
    // Change the count in the cart too.
    await t.tap(find.byKey(const ValueKey('cart-i1-plus')));
    await settle(t);
    await t.tap(find.byKey(const ValueKey('cart-i1-minus')));
    await settle(t);
    expect(find.text('₹120.00'), findsWidgets);
    expect(find.text('− ₹12.00'), findsOneWidget, reason: '10% ChargeKaro deal');
    expect(find.text('₹5.40'), findsOneWidget, reason: '5% GST on the discounted food');
    expect(find.text('₹14.99'), findsOneWidget, reason: 'platform fee');
    expect(find.text('Pay ₹128.39'), findsOneWidget);
    expect(find.text('You save ₹12.00 with ChargeKaro'), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('food-pay')));
    await settle(t);
    await t.tap(find.byKey(const ValueKey('mock-food-success')));
    await settle(t);

    final sent = verify(() => r.createFoodCheckout(captureAny())).captured.single as FoodCart;
    expect(sent.quantityOf('i1'), 2);
    expect(find.text('FD-1001'), findsOneWidget);
    expect(find.byKey(const ValueKey('food-pickup-code')), findsOneWidget);
    expect(find.text('4821'), findsOneWidget);
    expect(find.text('Order placed! We will tell you when the restaurant accepts.'), findsOneWidget);
  });

  testWidgets('rejected order shows the reason and the refund; no pickup code', (t) async {
    await pump(t, '/food-orders/o1', repo(orderStatus: 'rejected'));
    expect(find.textContaining('Out of batter'), findsOneWidget);
    expect(find.text('Full refund of ₹128.39 on its way'), findsOneWidget);
    expect(find.byKey(const ValueKey('food-pickup-code')), findsNothing);
  });

  testWidgets('Bookings: status filters on top, Charging | Food below; the same filter applies to food', (t) async {
    await pump(t, '/bookings', repo());
    expect(find.byKey(const ValueKey('bookings-kind-charging')), findsOneWidget);
    expect(find.byKey(const ValueKey('tab-upcoming')), findsOneWidget);
    // Upcoming / Past / Cancelled / Roadside sit above Charging | Food.
    expect(t.getTopLeft(find.byKey(const ValueKey('tab-upcoming'))).dy,
        lessThan(t.getTopLeft(find.byKey(const ValueKey('bookings-kind-charging'))).dy));
    await t.tap(find.byKey(const ValueKey('bookings-kind-food')));
    await settle(t);
    // A placed order is upcoming.
    expect(find.byKey(const ValueKey('food-order-o1')), findsOneWidget);
    expect(find.text('Annapurna Tiffin · FD-1001'), findsOneWidget);
    expect(find.byKey(const ValueKey('tab-upcoming')), findsOneWidget, reason: 'filters stay on the Food tab');
    await t.tap(find.byKey(const ValueKey('tab-past')));
    await settle(t);
    expect(find.byKey(const ValueKey('food-order-o1')), findsNothing);
    expect(find.byKey(const ValueKey('bookings-kind-food')), findsOneWidget, reason: 'still on Food');
    await t.tap(find.byKey(const ValueKey('tab-cancelled')));
    await settle(t);
    expect(find.byKey(const ValueKey('food-order-o1')), findsNothing);
    // Roadside is no longer a status filter; Assistance sits beside Food.
    expect(find.byKey(const ValueKey('tab-roadside')), findsNothing);
    expect(find.byKey(const ValueKey('bookings-kind-assist')), findsOneWidget);
  });

  test('bill matches the server: discount on food, GST after discount, fee not discounted', () {
    final b = FoodBill.of(subtotalPaise: 21000, discountPercent: 10, gstPercent: 5, platformFee: const Money(1499));
    expect(b.discount.paise, 2100);
    expect(b.gst.paise, 945);
    expect(b.total.paise, 21000 - 2100 + 945 + 1499);
  });
}
