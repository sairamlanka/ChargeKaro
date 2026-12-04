import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:retailer_app/data/local_store.dart';
import 'package:retailer_app/state/providers.dart';
import 'package:retailer_app/ui/profile/payments_screen.dart';

import 'payments_fixtures.dart';
import 'support.dart';

void main() {
  late LocalStore store;
  setUp(() async => store = await LocalStore.memory());

  PaymentsApi fake() => PaymentsApi((fn, p) async => switch (fn) {
        'my_payments' => paymentsFixture,
        'my_payment' => p['p_order'] == '4a4470cc-3a9a-4a96-8836-903cc1430f2c' ? foodReceiptFixture : walkInReceiptFixture,
        _ => null,
      });

  GoRouter router(String start) => GoRouter(initialLocation: start, routes: [
        GoRoute(path: '/profile/payments', builder: (_, _) => const PaymentsScreen()),
        GoRoute(path: '/profile/payments/:id', builder: (_, s) => PaymentReceiptScreen(id: s.pathParameters['id']!)),
        GoRoute(path: '/booking/:id', builder: (_, s) => Text('booking ${s.pathParameters['id']}')),
        GoRoute(path: '/support/new', builder: (_, s) => Text('support ${s.uri.queryParameters['booking']}')),
      ]);

  Future<void> pump(WidgetTester t, String start, {String? user = 'c1', Locale locale = const Locale('en')}) async {
    t.view.physicalSize = const Size(800, 1800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(harness(
      store: store,
      locale: locale,
      router: router(start),
      overrides: [
        paymentsApiProvider.overrideWithValue(fake()),
        retailRepositoryProvider.overrideWithValue(mockRepo(userId: user)),
        customerIdProvider.overrideWith((ref) => Stream.value(user)),
      ],
    ));
    await settle(t);
  }

  testWidgets('list shows totals and every kind of payment with its refund state', (t) async {
    await pump(t, '/profile/payments');
    expect(find.text('Payments and refunds'), findsOneWidget);
    expect(find.byKey(const ValueKey('ph-paid')), findsOneWidget);
    expect(find.text('₹1,322.49'), findsOneWidget, reason: 'total paid');
    expect(find.text('Refund on its way'), findsOneWidget);
    expect(find.text('Plug-in charging · Test Station'), findsOneWidget);
    expect(find.text('Food order · Annapurna Tiffin'), findsOneWidget);
    expect(find.text('Fully refunded'), findsNWidgets(2));
    expect(find.text('₹200.00 refund on its way'), findsOneWidget);
  });

  testWidgets('walk-in receipt: charging + booking fee, refunds with reasons, open booking', (t) async {
    await pump(t, '/profile/payments');
    await t.tap(find.byKey(const ValueKey('ph-row-CKPDZD7BSM29')));
    await settle(t);
    expect(find.text('Charging (25 kWh)'), findsOneWidget);
    expect(find.text('Booking fee'), findsOneWidget);
    expect(find.byKey(const ValueKey('ph-total')), findsOneWidget);
    expect(find.text('You paid'), findsOneWidget);
    expect(find.text('Refunded to you'), findsNWidgets(2));
    expect(find.textContaining('Charging not started'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('ph-open-booking')));
    await settle(t);
    expect(find.text('booking 821f5e29-c18a-49d9-850c-96845d3f5407'), findsOneWidget);
  });

  testWidgets('food receipt: platform fee, saving and rejection reason; help has no booking', (t) async {
    await pump(t, '/profile/payments/4a4470cc-3a9a-4a96-8836-903cc1430f2c');
    expect(find.text('Food (after discount, with GST)'), findsOneWidget);
    expect(find.text('Platform fee'), findsOneWidget);
    expect(find.text('You saved'), findsOneWidget);
    expect(find.textContaining('Rejected by restaurant'), findsOneWidget);
    expect(find.byKey(const ValueKey('ph-open-booking')), findsNothing);
    await t.tap(find.byKey(const ValueKey('ph-help')));
    await settle(t);
    expect(find.text('support null'), findsOneWidget);
  });

  testWidgets('Telugu', (t) async {
    await pump(t, '/profile/payments', locale: const Locale('te'));
    expect(find.text('చెల్లింపులు మరియు రీఫండ్‌లు'), findsOneWidget);
    expect(find.text('పూర్తిగా తిరిగి ఇచ్చాం'), findsNWidgets(2));
  });

  testWidgets('guests are asked to sign in', (t) async {
    await pump(t, '/profile/payments', user: null);
    expect(find.text('Sign in to see your payments and refunds.'), findsOneWidget);
  });
}
