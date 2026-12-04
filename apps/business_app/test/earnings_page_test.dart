import 'package:business_app/pages/earnings/earnings_page.dart';
import 'package:business_app/state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_models/shared_models.dart';

import 'earnings_fixtures.dart';

BusinessAccess _access(BusinessMemberRole role, {Set<BusinessPermission> permissions = const {}}) => BusinessAccess(
      businessId: 'b1',
      businessName: 'Volt Hub',
      businessStatus: BusinessStatus.active,
      memberId: 'm1',
      role: role,
      permissions: permissions,
      stationIds: const ['s1'],
    );

void main() {
  final calls = <String, Map<String, Object?>>{};
  EarningsApi fake({Map<String, dynamic>? earnings}) => EarningsApi((fn, p) async {
        calls[fn] = p;
        return switch (fn) {
          'fin_partner_earnings' => earnings ?? earningsFixture,
          'fin_partner_order_list' => ordersFixture,
          'fin_partner_order' => orderFixture,
          _ => null,
        };
      });

  Future<void> pump(WidgetTester tester, {Map<String, dynamic>? earnings}) async {
    tester.view.physicalSize = const Size(900, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        earningsApiProvider.overrideWithValue(fake(earnings: earnings)),
        currentAccessProvider.overrideWithValue(_access(BusinessMemberRole.owner)),
      ],
      child: MaterialApp(
        builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: true), child: child!),
        home: const EarningsPage(),
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('owner sees money waiting, earnings by service, payouts and the statement', (tester) async {
    await pump(tester);
    expect(calls['fin_partner_earnings']!['p_business'], 'b1');
    expect(find.text('₹500.00'), findsWidgets, reason: 'waiting to be paid');
    expect(find.text('Waiting to be paid to you'), findsOneWidget);
    expect(find.byKey(const ValueKey('earn-stream-prepaid_charging')), findsOneWidget);
    expect(find.text('Walk-in prepaid'), findsWidgets);
    expect(find.text('₹800.00'), findsWidgets, reason: 'earned');
    expect(find.text('ChargeKaro fee'), findsWidgets);
    expect(find.textContaining('Razorpay Route'), findsOneWidget);
    expect(find.textContaining('trf_'), findsOneWidget);
    expect(find.text('Monthly statement'), findsOneWidget);
    expect(find.text('CKG510CH9RJR · Test Station'), findsOneWidget);
    expect(find.text('Paid'), findsWidgets);
    expect(find.text('Waiting'), findsWidgets);
  });

  testWidgets('tapping an order shows what the customer paid, our fee and what you get', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const ValueKey('earn-order-CKG510CH9RJR')));
    await tester.pumpAndSettle();
    expect(find.byType(EarningOrderSheet), findsOneWidget);
    expect(find.text('What happened'), findsOneWidget);
    expect(find.text('Customer paid'), findsWidgets);
    expect(find.text('Refund to customer'), findsOneWidget);
    expect(find.text('−₹200.00 to you'), findsOneWidget);
    expect(find.text('Paid to you'), findsWidgets);
  });

  testWidgets('changing the dates asks again; nothing paid shows a friendly note', (tester) async {
    await pump(tester, earnings: {
      'is_owner': false, 'streams': [], 'payouts': [], 'statement': [], 'waiting_paise': 0, 'paid_in_period_paise': 0,
      'totals': {'orders': 0, 'earned_paise': 0},
    });
    expect(find.textContaining('No paid orders in these dates'), findsOneWidget);
    expect(find.text('Monthly statement'), findsNothing, reason: 'statement is for owners');
    await tester.tap(find.byKey(const ValueKey('earn-range-last_month')));
    await tester.pumpAndSettle();
    final from = DateTime.parse(calls['fin_partner_earnings']!['p_from'] as String);
    expect(from.day, 1);
    expect(from.month, DateTime(DateTime.now().year, DateTime.now().month - 1).month);
  });

  test('who gets the Earnings item', () {
    expect(canSeeEarnings(_access(BusinessMemberRole.owner)), isTrue);
    expect(canSeeEarnings(_access(BusinessMemberRole.stationManager, permissions: {BusinessPermission.reportsView})), isTrue);
    expect(canSeeEarnings(_access(BusinessMemberRole.stationManager)), isFalse);
    expect(canSeeEarnings(_access(BusinessMemberRole.stationStaff, permissions: {BusinessPermission.reportsView})), isFalse);
    expect(canSeeEarnings(_access(BusinessMemberRole.restaurantStaff, permissions: {BusinessPermission.foodOrders})), isFalse);
    expect(canSeeEarnings(null), isFalse);
  });

  test('date ranges', () {
    final r = earningsRange('last_month', now: DateTime(2026, 1, 15));
    expect(r.from, DateTime(2025, 12, 1));
    expect(r.to, DateTime(2025, 12, 31));
    expect(earningsRange('this_month', now: DateTime(2026, 11, 29)).from, DateTime(2026, 11, 1));
  });
}
