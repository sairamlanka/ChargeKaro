import 'package:business_app/pages/restaurant/food_orders_page.dart';
import 'package:business_app/pages/restaurant/restaurant_state.dart';
import 'package:business_app/state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_models/shared_models.dart' hide FoodOrderPage;

FoodOrder _order(String status, {Map<String, Object?> extra = const {}}) => FoodOrder.fromJson({
      'id': 'o1',
      'order_no': 'FD-1001',
      'restaurant_id': 'r1',
      'booking_id': 'bk1',
      ...extra,
      'customer_first_name': 'Ravi',
      'status': status,
      'ready_by': DateTime.now().add(const Duration(hours: 1)).toUtc().toIso8601String(),
      'accept_by': DateTime.now().add(const Duration(minutes: 8)).toUtc().toIso8601String(),
      'created_at': DateTime.now().toUtc().toIso8601String(),
      'food_subtotal_paise': 12000,
      'items': [
        {'name': 'Idli', 'item_type': 'veg', 'price_paise': 6000, 'quantity': 2},
      ],
    });

void main() {
  Future<void> pump(WidgetTester t, String status, {Map<String, Object?> extra = const {}}) async {
    t.view.physicalSize = const Size(800, 1600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(ProviderScope(
      overrides: [
        currentAccessProvider.overrideWithValue(const BusinessAccess(
          businessId: 'b1',
          businessName: 'Volt Hub',
          businessStatus: BusinessStatus.active,
          memberId: 'm1',
          role: BusinessMemberRole.owner,
          permissions: {},
          stationIds: ['s1'],
        )),
        foodOrdersProvider('r1').overrideWith((ref) => Stream.value([_order(status, extra: extra)])),
        foodOrderHistoryProvider('r1').overrideWith((ref) async => const <FoodOrder>[]),
      ],
      child: const MaterialApp(home: FoodOrderPage(orderId: 'o1', restaurantId: 'r1')),
    ));
    await t.pumpAndSettle();
  }

  testWidgets('new order: Reject and Accept side by side, above the items', (t) async {
    await pump(t, 'placed');
    final reject = t.getRect(find.byKey(const ValueKey('food-reject')));
    final accept = t.getRect(find.byKey(const ValueKey('food-accept')));
    expect(reject.top, accept.top, reason: 'same row');
    expect(reject.right, lessThan(accept.left), reason: 'Reject on the left, Accept on the right');
    expect(accept.bottom, lessThan(t.getRect(find.text('Timing')).top), reason: 'at the top of the order');
    final style = t.widget<FilledButton>(find.descendant(of: find.byKey(const ValueKey('food-accept')), matching: find.byWidgetPredicate((w) => w is FilledButton))).style!;
    expect(style.backgroundColor!.resolve({}), const Color(0xFF1B873F), reason: 'Accept is green');
  });

  testWidgets('ready order: no-show and picked up side by side', (t) async {
    await pump(t, 'ready');
    expect(t.getRect(find.byKey(const ValueKey('food-no-show'))).top, t.getRect(find.byKey(const ValueKey('food-picked-up'))).top);
    expect(find.byKey(const ValueKey('food-accept')), findsNothing);
  });

  final slot = {
    'station_name': 'Volt Hub MG Road',
    'slot_start': DateTime.now().add(const Duration(hours: 1)).toUtc().toIso8601String(),
    'slot_end': DateTime.now().add(const Duration(hours: 2)).toUtc().toIso8601String(),
  };

  testWidgets('dine-in order shows the table and no charging slot', (t) async {
    await pump(t, 'placed', extra: {'booking_id': null, 'order_type': 'dine_in', 'table_label': 'Table 4'});
    expect(find.text('Dine-in · Table 4'), findsOneWidget);
    expect(find.text('Charging slot'), findsNothing);
  });

  testWidgets('takeaway order says so', (t) async {
    await pump(t, 'placed', extra: {'booking_id': null, 'order_type': 'takeaway'});
    expect(find.text('Takeaway at the counter'), findsOneWidget);
  });

  testWidgets('slot details only for advance bookings, not Plug-in charging', (t) async {
    await pump(t, 'placed', extra: {'booking': {...slot, 'kind': 'advance'}});
    expect(find.text('Charging slot'), findsOneWidget);
    expect(find.text('Advance charging booking'), findsOneWidget);
  });

  testWidgets('Plug-in charging food: cook now, no slot', (t) async {
    await pump(t, 'placed', extra: {'booking': {...slot, 'kind': 'walk_in'}});
    expect(find.text('Charging slot'), findsNothing);
    expect(find.text('Plug-in charging (cook now)'), findsOneWidget);
  });
}
