import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:retailer_app/app.dart';
import 'package:retailer_app/data/food_models.dart';
import 'package:retailer_app/data/local_store.dart';
import 'package:retailer_app/data/place_qr.dart';
import 'package:retailer_app/state/providers.dart';
import 'package:retailer_app/ui/common/brand_header.dart';
import 'package:retailer_app/ui/scan/scan_screen.dart';
import 'package:shared_data/shared_data.dart';

import 'support.dart';

final _soon = DateTime.now().add(const Duration(minutes: 50)).toUtc();
final _menu = {
  'id': 'r1',
  'name': 'Annapurna Tiffin',
  'cuisine': 'South Indian',
  'address_line1': '12 Station Road',
  'city': 'Bengaluru',
  'latitude': 12.975,
  'longitude': 77.596,
  'distance_m': 0,
  'discount_percent': 0,
  'gst_percent': 5,
  'open_now': true,
  'open_at_slot': true,
  'accepting_orders': true,
  'item_count': 1,
  'veg_only': true,
  'platform_fee_paise': 1499,
  'categories': [
    {'id': 'c1', 'name': 'Breakfast'},
  ],
  'items': [
    {'id': 'i1', 'category_id': 'c1', 'name': 'Idli', 'price_paise': 6000, 'item_type': 'veg', 'prep_minutes': 10, 'is_available': true},
  ],
};

final _here = {..._menu, 'can_order_here': true, 'dine_in_fee_paise': 0, 'tables': ['Table 1', 'Table 2', 'Table 3', 'Table 4'], 'bookings': []};

Map<String, Object?> _booking(String id, {bool walkIn = true}) => {
      'id': id,
      'reference': 'CK$id',
      'station_name': 'Test Station',
      'kind': walkIn ? 'walk_in' : 'advance',
      'start_at': DateTime.now().subtract(const Duration(minutes: 5)).toUtc().toIso8601String(),
      'end_at': _soon.toIso8601String(),
    };

void main() {
  setUpAll(() => registerFallbackValue(const FoodCart(bookingId: '', restaurantId: '', restaurantName: '')));
  group('place QR payload', () {
    test('our link, the app link and a typed code are read; anything else is not ours', () {
      expect(PlaceQr.parse('https://chargekaro.in/q/k7m2q9x4c8r1tz'), 'k7m2q9x4c8r1tz');
      expect(PlaceQr.parse('https://www.chargekaro.in/q/K7M2Q9X4C8R1TZ'), 'k7m2q9x4c8r1tz');
      expect(PlaceQr.parse('chargekaro://q/k7m2q9x4c8r1tz'), 'k7m2q9x4c8r1tz');
      expect(PlaceQr.parse(' k7m2-q9x4-c8r1-tz '), 'k7m2q9x4c8r1tz');
      expect(PlaceQr.parse('https://evil.example/q/k7m2q9x4c8r1tz'), isNull);
      expect(PlaceQr.parse('http://chargekaro.in/q/k7m2q9x4c8r1tz'), isNull, reason: 'https only');
      expect(PlaceQr.parse('https://chargekaro.in/q/short'), isNull);
      expect(PlaceQr.parse('https://chargekaro.in/x/k7m2q9x4c8r1tz'), isNull);
      expect(PlaceQr.parse('CKB2:abcdef'), isNull);
      expect(PlaceQr.looksLikeBookingQr('CKB2:abcdef'), isTrue);
      expect(PlaceQr.looksLikeBookingQr('hello'), isFalse);
    });

    test('a code opens the restaurant menu, the scanned charger, or the station', () {
      expect(PlaceQr.route(const PlaceQrTarget(kind: PlaceQrKind.restaurant, restaurantId: 'r1')), '/food/r/r1');
      expect(PlaceQr.route(const PlaceQrTarget(kind: PlaceQrKind.charger, stationId: 's1', pointId: 'p1')), '/station/s1/connectors?mode=walkin&point=p1');
      expect(PlaceQr.route(const PlaceQrTarget(kind: PlaceQrKind.station, stationId: 's1')), '/station/s1/connectors?mode=walkin');
      expect(PlaceQr.route(const PlaceQrTarget(kind: PlaceQrKind.table, restaurantId: 'r1', table: 'Table 4')), '/food/r/r1?table=Table+4');
    });
  });

  group('bottom bar, profile and scanner', () {
    late LocalStore store;
    late ValueChanged<String> scan;
    setUp(() async => store = await LocalStore.memory());

    Widget app(MockRepo repo) => harness(store: store, router: buildRouter(), overrides: [
          retailRepositoryProvider.overrideWithValue(repo),
          qrCameraProvider.overrideWithValue((context, onScan, _) {
            scan = onScan;
            return const ColoredBox(key: ValueKey('fake-camera'), color: Colors.black);
          }),
        ]);

    testWidgets('Explore, Bookings, Scan in the middle, Assistance, Map; no Profile tab; Profile is top right', (t) async {
      usePhone(t);
      final repo = mockRepo(userId: 'u1', phone: '+919999999999');
      when(() => repo.profile()).thenAnswer((_) async => null);
      await t.pumpWidget(app(repo));
      await settle(t);
      final bar = t.widget<NavigationBar>(find.byType(NavigationBar));
      expect(bar.destinations.length, 5);
      expect(find.descendant(of: find.byType(NavigationBar), matching: find.text('Profile')), findsNothing);
      expect(find.descendant(of: find.byType(NavigationBar), matching: find.text('Scan')), findsOneWidget);
      final x = [for (final l in ['Explore', 'Bookings', 'Scan', 'Assistance', 'Map']) t.getCenter(find.descendant(of: find.byType(NavigationBar), matching: find.text(l))).dx];
      expect(x, orderedEquals([...x]..sort()));
      expect(find.descendant(of: find.byType(BrandTopRow), matching: find.byIcon(Icons.confirmation_number_outlined)), findsNothing, reason: 'ticket icon removed');
      await t.tap(find.byKey(const ValueKey('header-profile')));
      await settle(t);
      expect(find.widgetWithText(AppBar, 'Profile'), findsOneWidget);
    });

    testWidgets('scanning a restaurant QR opens its menu; with one charging booking near it, Order now opens ordering', (t) async {
      usePhone(t);
      final repo = mockRepo(userId: 'u1', phone: '+919999999999');
      when(() => repo.profile()).thenAnswer((_) async => null);
      when(() => repo.resolvePlaceQr('k7m2q9x4c8r1tz')).thenAnswer((_) async => const PlaceQrTarget(kind: PlaceQrKind.restaurant, restaurantId: 'r1', name: 'Annapurna Tiffin'));
      when(() => repo.restaurantMenu('r1')).thenAnswer((_) async => ScannedRestaurantMenu.fromJson({..._menu, 'bookings': [_booking('b1')]}));
      when(() => repo.foodMenu(any(), any())).thenThrow(const AppFailure(FailureKind.server, 'test_stop', 'stop'));
      await t.pumpWidget(app(repo));
      await settle(t);
      await t.tap(find.byKey(scanButtonKey));
      await settle(t);
      expect(find.byKey(const ValueKey('fake-camera')), findsOneWidget);

      scan('https://example.com/not-ours');
      await settle(t);
      expect(find.text('This is not a ChargeKaro place QR. Try the sticker with the ChargeKaro logo.'), findsOneWidget);

      scan('https://chargekaro.in/q/k7m2q9x4c8r1tz');
      await settle(t);
      expect(find.widgetWithText(AppBar, 'Annapurna Tiffin'), findsOneWidget);
      expect(find.text('Idli'), findsOneWidget);
      expect(find.text('Order for your charging at Test Station'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('scan-menu-booking-b1')));
      await settle(t);
      verify(() => repo.foodMenu('b1', 'r1')).called(greaterThan(0));
    });

    testWidgets('restaurant not taking orders and no booking near it: menu to look at only', (t) async {
      usePhone(t);
      final repo = mockRepo(userId: 'u1', phone: '+919999999999');
      when(() => repo.profile()).thenAnswer((_) async => null);
      when(() => repo.restaurantMenu('r1')).thenAnswer((_) async => ScannedRestaurantMenu.fromJson({..._menu, 'bookings': []}));
      await t.pumpWidget(harness(store: store, router: buildRouter(initialLocation: '/food/r/r1'), overrides: [retailRepositoryProvider.overrideWithValue(repo)]));
      await settle(t);
      expect(find.byKey(const ValueKey('scan-menu-closed')), findsOneWidget);
      expect(find.byKey(const ValueKey('scan-here')), findsNothing);
      expect(find.text('Idli'), findsOneWidget);
    });

    testWidgets('table QR: no booking needed; orders at that table with no platform fee', (t) async {
      // Wide enough for the cart button in the test font (as in food_order_test).
      t.view.physicalSize = const Size(800, 1800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final repo = mockRepo(userId: 'u1', phone: '+919999999999');
      when(() => repo.profile()).thenAnswer((_) async => null);
      when(() => repo.resolvePlaceQr('k7m2q9x4c8r1tz'))
          .thenAnswer((_) async => const PlaceQrTarget(kind: PlaceQrKind.table, restaurantId: 'r1', name: 'Annapurna Tiffin', table: 'Table 4'));
      final scanned = ScannedRestaurantMenu.fromJson(_here);
      when(() => repo.restaurantMenu('r1')).thenAnswer((_) async => scanned);
      when(() => repo.foodMenu(any(), 'r1')).thenAnswer((i) async => FoodMenu.here(scanned, i.positionalArguments.first as String));
      FoodCart? sent;
      when(() => repo.createFoodCheckout(any())).thenAnswer((i) async {
        sent = i.positionalArguments.first as FoodCart;
        throw const AppFailure(FailureKind.server, 'test_stop', 'Stopped in test');
      });
      await t.pumpWidget(harness(store: store, router: buildRouter(initialLocation: '/q/k7m2q9x4c8r1tz'), overrides: [retailRepositoryProvider.overrideWithValue(repo)]));
      await settle(t);
      expect(find.text("You're at Table 4"), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('scan-here-order')));
      await settle(t);
      verify(() => repo.foodMenu('table~Table 4', 'r1')).called(greaterThan(0));
      expect(find.text('Dine-in at Table 4 · cooked as soon as you order'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('food-add-i1')));
      await settle(t);
      await t.tap(find.byKey(const ValueKey('food-view-cart')));
      await settle(t);
      expect(find.byKey(const ValueKey('food-cart-table')), findsOneWidget);
      await t.scrollUntilVisible(find.text('Free'), 200, scrollable: find.byType(Scrollable).first);
      expect(find.text('Free'), findsOneWidget);
      expect(find.text('Pay ₹63.00'), findsOneWidget, reason: '60 + 5% GST, no fee');
      await t.tap(find.byKey(const ValueKey('food-pay')));
      await settle(t);
      expect(sent?.bookingId, 'table~Table 4');
      expect(FoodHere.tableOf(sent!.bookingId), 'Table 4');
    });

    testWidgets('counter QR: pick a table or Takeaway; charging bookings are offered too', (t) async {
      usePhone(t);
      final repo = mockRepo(userId: 'u1', phone: '+919999999999');
      when(() => repo.profile()).thenAnswer((_) async => null);
      final scanned = ScannedRestaurantMenu.fromJson({..._here, 'bookings': [_booking('b1')]});
      when(() => repo.restaurantMenu('r1')).thenAnswer((_) async => scanned);
      when(() => repo.foodMenu(any(), 'r1')).thenAnswer((i) async => FoodMenu.here(scanned, i.positionalArguments.first as String));
      await t.pumpWidget(harness(store: store, router: buildRouter(initialLocation: '/food/r/r1'), overrides: [retailRepositoryProvider.overrideWithValue(repo)]));
      await settle(t);
      expect(find.text('Where are you sitting?'), findsOneWidget);
      expect(find.byKey(const ValueKey('scan-here-table-Table 1')), findsOneWidget);
      expect(find.text('Or order for your charging'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('scan-here-takeaway')));
      await settle(t);
      verify(() => repo.foodMenu('takeaway', 'r1')).called(greaterThan(0));
      expect(find.text('Takeaway · cooked as soon as you order'), findsOneWidget);
    });

    testWidgets('a code that is not a live place says so and offers to scan again', (t) async {
      usePhone(t);
      final repo = mockRepo(userId: 'u1', phone: '+919999999999');
      when(() => repo.profile()).thenAnswer((_) async => null);
      when(() => repo.resolvePlaceQr(any())).thenThrow(const AppFailure(FailureKind.notFound, 'qr_not_found', 'nope'));
      await t.pumpWidget(harness(store: store, router: buildRouter(initialLocation: '/q/zzzzzzzzzzzzzz'), overrides: [retailRepositoryProvider.overrideWithValue(repo)]));
      await settle(t);
      expect(find.text('QR not recognised'), findsOneWidget);
      expect(find.text('Scan again'), findsOneWidget);
    });
  });
}
