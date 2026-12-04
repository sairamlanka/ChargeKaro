import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:retailer_app/app.dart';
import 'package:retailer_app/data/local_store.dart';
import 'package:retailer_app/state/providers.dart';
import 'package:shared_data/shared_data.dart';

import 'support.dart';

class _MockAssist extends Mock implements AssistanceRepository {}

void main() {
  setUpAll(() => registerFallbackValue(DateTime.utc(2000)));

  late LocalStore store;
  setUp(() async {
    store = await LocalStore.memory();
    await store.setConnectorChoice(null);
  });

  test('a saved session that is not a customer account is signed out at start', () async {
    final repo = mockRepo(userId: 'admin-1');
    when(() => repo.hasCustomerAccess()).thenAnswer((_) async => false);
    when(() => repo.signOut()).thenAnswer((_) async {});
    final c = ProviderContainer(overrides: [retailRepositoryProvider.overrideWithValue(repo), localStoreProvider.overrideWithValue(store)]);
    addTearDown(c.dispose);
    c.listen(customerIdProvider, (_, _) {});
    await c.read(customerIdProvider.future);
    verify(() => repo.signOut()).called(1);
  });

  test('a customer session is kept', () async {
    final repo = mockRepo(userId: 'u1');
    final c = ProviderContainer(overrides: [retailRepositoryProvider.overrideWithValue(repo), localStoreProvider.overrideWithValue(store)]);
    addTearDown(c.dispose);
    c.listen(customerIdProvider, (_, _) {});
    expect(await c.read(customerIdProvider.future), 'u1');
    verifyNever(() => repo.signOut());
  });

  testWidgets('Bookings > Assistance > "get roadside help" switches to the Assistance tab; filters fit on one line', (t) async {
    usePhone(t);
    final repo = mockRepo(userId: 'u1', phone: '+919999999999');
    when(() => repo.profile()).thenAnswer((_) async => null);
    when(() => repo.myBookings()).thenAnswer((_) async => const []);
    when(() => repo.myWaitlist()).thenAnswer((_) async => const []);
    final assist = _MockAssist();
    when(() => assist.myRequest()).thenAnswer((_) async => null);
    when(() => assist.myRequests()).thenAnswer((_) async => const []);
    await t.pumpWidget(harness(store: store, router: buildRouter(), overrides: [
      retailRepositoryProvider.overrideWithValue(repo),
      assistanceRepositoryProvider.overrideWithValue(assist),
    ]));
    await settle(t);
    await t.tap(find.text('Bookings').last);
    await settle(t);

    // Upcoming / Past / Cancelled: one line each.
    for (final k in ['upcoming', 'past', 'cancelled']) {
      final h = t.getSize(find.byKey(ValueKey('tab-$k'))).height;
      expect(h, lessThan(30), reason: '$k is $h high');
    }

    expect(find.byKey(const ValueKey('tab-roadside')), findsNothing);
    await t.tap(find.byKey(const ValueKey('bookings-kind-assist')));
    await settle(t);
    await t.tap(find.text('Breakdown? Get roadside help'));
    await settle(t);
    final bar = t.widget<NavigationBar>(find.byType(NavigationBar));
    expect(bar.selectedIndex, 3, reason: 'the Assistance tab is selected (Scan sits in the middle)');
    expect(find.text('Need Assistance Now'), findsOneWidget);

    // Back to Bookings with one tap: the bookings list, not the assistance page.
    await t.tap(find.text('Bookings').last);
    await settle(t);
    expect(t.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex, 1);
    expect(find.byKey(const ValueKey('tab-upcoming')), findsOneWidget);
  });
}
