import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:retailer_app/data/local_store.dart';
import 'package:retailer_app/data/models.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:retailer_app/data/slot_suggestion.dart';
import 'package:retailer_app/state/booking_flow.dart';
import 'package:retailer_app/state/providers.dart';
import 'package:retailer_app/ui/booking/confirmation_screen.dart';
import 'package:retailer_app/ui/station/slots_screen.dart';
import 'package:shared_models/shared_models.dart';

import 'support.dart';

const lengths = [30, 60, 90, 120];
final nexon = VehicleProfile.ofModel(testCars[0]);
final windsor = VehicleProfile.ofModel(testCars[1]);
final comet = VehicleProfile.ofModel(testCars[2]);

void main() {
  group('suggested slot length', () {
    test('Nexon.ev 45 on a 60 kW DC charger, 20 -> 80%: about 40 min, so 1 h', () {
      final plan = ChargePlan.at(nexon, fromPercent: 20, toPercent: 80, chargerKw: 60, dc: true);
      expect(plan.powerKw, 45, reason: "the car's average DC speed, below the charger's 60 kW");
      expect(plan.energyKwh, closeTo(27, 0.01));
      expect(plan.minutes, closeTo(39.6, 0.1));
      final s = SlotSuggestion.pick(plan, lengths);
      expect(s.minutes, 60);
      expect(s.capped, isFalse);
      expect(s.reachPercent, 80);
      expect(s.reachFor(30), 65);
    });

    test('a slower charger than the car sets the speed', () {
      final plan = ChargePlan.at(nexon, fromPercent: 20, toPercent: 80, chargerKw: 25, dc: true);
      expect(plan.powerKw, 25);
      expect(SlotSuggestion.pick(plan, lengths).minutes, 90);
    });

    test('slow AC charge is capped at the longest slot and says what it reaches', () {
      final plan = ChargePlan.at(windsor, fromPercent: 20, toPercent: 80, chargerKw: 7.4, dc: false);
      final s = SlotSuggestion.pick(plan, lengths);
      expect(s.minutes, 120);
      expect(s.capped, isTrue);
      expect(s.reachPercent, 55);
      expect(s.neededMinutes, greaterThan(200));
    });

    test('a car without DC charges at its AC speed even at a DC charger', () {
      final plan = ChargePlan.at(comet, fromPercent: 20, toPercent: 80, chargerKw: 60, dc: true);
      expect(plan.powerKw, 3.3);
      expect(plan.dc, isFalse);
    });

    test('above 80% on DC adds time, but not a much longer slot for the last few %', () {
      final plan = ChargePlan.at(nexon, fromPercent: 20, toPercent: 100, chargerKw: 60, dc: true);
      expect(plan.minutes, closeTo(66, 0.5));
      final s = SlotSuggestion.pick(plan, lengths);
      expect(s.minutes, 60, reason: '1 h already reaches 95%');
      expect(s.shortened, isTrue);
      expect(s.reachPercent, 95);
    });

    test('above 80% with a bigger gap still suggests the longer slot', () {
      final plan = ChargePlan.at(nexon, fromPercent: 10, toPercent: 100, chargerKw: 60, dc: true);
      final s = SlotSuggestion.pick(plan, lengths);
      expect(s.minutes, 90);
      expect(s.shortened, isFalse);
      expect(s.reachPercent, 100);
    });

    test('no charging needed when the battery is already at the target', () {
      final plan = ChargePlan.at(nexon, fromPercent: 85, toPercent: 80, chargerKw: 60, dc: true);
      final s = SlotSuggestion.pick(plan, lengths);
      expect(s.noChargeNeeded, isTrue);
      expect(s.minutes, isNull);
      expect(s.cost([const Money(1800)]), isNull);
    });

    test('estimated cost uses the energy drawn, cheapest to dearest charger', () {
      final plan = ChargePlan.at(nexon, fromPercent: 20, toPercent: 80, chargerKw: 60, dc: true);
      final s = SlotSuggestion.pick(plan, lengths);
      final (low, high) = s.cost([const Money(2000), const Money(1800)])!;
      expect(low.paise, 53500, reason: '27 kWh + 10% = 29.7 kWh × ₹18 = ₹534.60, shown as ₹535');
      expect(high.paise, 59400);
      final (short, _) = s.cost([const Money(1800)], 30)!;
      expect(short.paise, lessThan(low.paise));
    });

    test('a car entered by hand uses typical speeds and is marked approximate', () {
      const car = VehicleProfile(batteryKwh: 30);
      expect(car.approximate, isTrue);
      expect(ChargePlan.at(car, fromPercent: 20, toPercent: 80, chargerKw: 60, dc: true).powerKw, ChargePlan.typicalDcKw);
      expect(nexon.approximate, isFalse);
      expect(comet.approximate, isFalse);
    });

    test('the saved car survives a round trip through the device store', () {
      final back = VehicleProfile.fromJson(nexon.copyWith(fromPercent: 30, toPercent: 90).toJson());
      expect(back.modelId, 'nexon45');
      expect(back.name, 'Tata Nexon.ev 45 kWh');
      expect(back.dcAvgKw, 45);
      expect(back.toPercent, 90);
      // Profiles saved before the car list keep working.
      expect(VehicleProfile.fromJson({'kwh': 40}).modelId, isNull);
      expect(VehicleProfile.fromJson({'kwh': 40}).goal, ChargeGoal.percent);
      final units = VehicleProfile.fromJson(nexon.copyWith(goal: ChargeGoal.amount, amountRupees: 500).toJson());
      expect(units.goal, ChargeGoal.amount);
      expect(units.amountRupees, 500);
    });
  });

  group('charge by units or amount', () {
    test('20 units from 20%: about 27 min, so 30 min, reaching about 60%', () {
      final plan = ChargePlan.forUnits(nexon, fromPercent: 20, units: 20, chargerKw: 60, dc: true);
      expect(plan.target, closeTo(60.4, 0.1), reason: '20 units − 10% losses = 18.2 kWh = 40% of 45 kWh');
      expect(plan.minutes, closeTo(26.7, 0.1));
      expect(plan.batteryLimited, isFalse);
      final s = SlotSuggestion.pick(plan, lengths);
      expect(s.minutes, 30);
      expect(s.unitsFor(), closeTo(20, 0.01));
      expect(s.reachPercent, 60);
      expect(s.unitsFor(60), closeTo(20, 0.01), reason: 'a longer slot does not draw more than asked');
      final (low, high) = s.cost([const Money(1800)])!;
      expect(low.paise, 36000);
      expect(high, low);
    });

    test('more units than the battery holds stops at full', () {
      final plan = ChargePlan.forUnits(nexon, fromPercent: 20, units: 60, chargerKw: 60, dc: true);
      expect(plan.target, 100);
      expect(plan.batteryLimited, isTrue);
      expect(plan.billedKwh(), closeTo(39.6, 0.01));
    });

    test('an amount buys units at the station price; the estimate is that amount', () {
      final car = nexon.copyWith(goal: ChargeGoal.amount, amountRupees: 500);
      final plan = ChargePlan.forGoal(car, chargerKw: 60, dc: true, pricePerKwh: const Money(1800))!;
      expect(plan.requestedUnits, closeTo(27.78, 0.01));
      expect(plan.target.round(), 76);
      final s = SlotSuggestion.pick(plan, lengths);
      expect(s.minutes, 60);
      expect(s.cost([const Money(1800)])!.$1.paise, 50000);
      // No price at the station: no plan from an amount.
      expect(ChargePlan.forGoal(car, chargerKw: 60, dc: true), isNull);
    });

    test('a fixed amount above 80% is not shortened', () {
      // 38 units from 20% ends near 97%; 1 h would reach 95%, which a
      // percentage goal would accept, but 38 units were asked for.
      final plan = ChargePlan.forUnits(nexon, fromPercent: 20, units: 38, chargerKw: 60, dc: true);
      final s = SlotSuggestion.pick(plan, lengths);
      expect(plan.toPercent, 97);
      expect(s.reachFor(60), 95);
      expect(s.shortened, isFalse);
      expect(s.minutes, 90);
    });

    test('units text drops a trailing .0', () {
      expect(unitsText(20), '20');
      expect(unitsText(27.777), '27.8');
    });

    test('the estimate goes with the booking and is kept on the device', () async {
      final store = await LocalStore.memory();
      final c = ProviderContainer(overrides: [localStoreProvider.overrideWithValue(store)]);
      addTearDown(c.dispose);
      c.read(bookingFlowProvider.notifier).selectSlot(
            stationId: 'st1',
            stationName: 'Demo',
            stationAddress: '',
            latitude: 0,
            longitude: 0,
            connector: null,
            connectorLabel: '',
            start: DateTime.utc(2026, 12, 1, 4),
            end: DateTime.utc(2026, 12, 1, 5),
            feePaise: 1200,
            chargeEstimate: const ChargeCostEstimate(low: Money(53500), high: Money(59400), units: 29.7),
          );
      final draft = c.read(bookingFlowProvider)!;
      expect(BookingDraft.fromJson(draft.toJson()).chargeEstimate?.low.paise, 53500, reason: 'survives the app closing');
      c.read(bookingFlowProvider.notifier).attachBooking('b9');
      await Future<void>.delayed(Duration.zero);
      expect(store.chargeEstimate('b9')?.high.paise, 59400);
      await store.clearOnSignOut();
      expect(store.chargeEstimate('b9'), isNull);
    });

    testWidgets('after payment the confirmation shows the estimated charging cost', (t) async {
      usePhone(t);
      final store = await LocalStore.memory();
      await store.saveChargeEstimate('b1', const ChargeCostEstimate(low: Money(53500), high: Money(53500), units: 29.7));
      final repo = mockRepo(userId: 'u1');
      when(() => repo.sessionPhone).thenReturn('+919876543210');
      when(() => repo.sessionPhoneVerified).thenReturn(true);
      when(() => repo.canVerifyPhone).thenReturn(true);
      when(() => repo.emailSignIn).thenReturn(false);
      when(() => repo.whatsappOtp).thenReturn(false);
      when(() => repo.profile()).thenAnswer((_) async => CustomerProfile.fromJson({'id': 'u1', 'email': 'ravi@example.com', 'email_verified_at': '2026-11-16T10:00:00Z'}));
      when(() => repo.booking(any())).thenAnswer((_) async => CustomerBooking.fromJson(bookingJson(id: 'b1')));
      await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)], child: const ConfirmationScreen(bookingId: 'b1')));
      await settle(t);
      expect(find.byKey(const ValueKey('charge-estimate')), findsOneWidget);
      expect(find.text('≈ ₹535'), findsOneWidget);
      expect(find.text('For about 29.7 units. Paid at the station, by what the charger measures.'), findsOneWidget);
    });
  });

  group('station popup', () {
    late LocalStore store;
    setUp(() async => store = await LocalStore.memory());

    /// Tomorrow 9:00 AM IST, every 30 min: 9:00 free, 9:30 free, 10:00 booked, 10:30 free.
    Future<MockRepo> open(WidgetTester t, {List<String>? states}) async {
      usePhone(t);
      final repo = mockRepo();
      final today = istDay(DateTime.now());
      final tomorrow = today.add(const Duration(days: 1));
      final from = DateTime.utc(tomorrow.year, tomorrow.month, tomorrow.day, 3, 30);
      when(() => repo.station('st1', lat: any(named: 'lat'), lng: any(named: 'lng')))
          .thenAnswer((_) async => StationDetail.fromJson({
                ...stationJson(),
                'points_detail': [
                  {...(stationJson()['points_detail'] as List).first as Map<String, Object?>, 'price_per_kwh_paise': 1800},
                ],
              }));
      when(() => repo.slots('st1', any())).thenAnswer((_) async {
        final g = gridJson(from, states ?? ['available', 'available', 'booked', 'available']);
        for (final p in g['points'] as List) {
          (p as Map<String, Object?>)['price_per_kwh_paise'] = 1800;
        }
        return SlotGrid.fromJson(g);
      });
      when(() => repo.stationReviews('st1')).thenAnswer((_) async => const StationReviews());
      final router = GoRouter(initialLocation: '/s', routes: [
        GoRoute(path: '/s', builder: (_, _) => SlotsScreen(stationId: 'st1', initialDate: tomorrow)),
      ]);
      await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)], router: router, askChargeNeeds: true));
      await settle(t);
      return repo;
    }

    Future<void> pickCar(WidgetTester t, String name) async {
      await t.tap(find.byKey(const ValueKey('car-dropdown')));
      await settle(t);
      await t.tap(find.text(name).last);
      await settle(t);
    }

    testWidgets('asks for car and battery, then suggests 1 h with the estimate', (t) async {
      await open(t);
      expect(find.text('How much charge do you need?'), findsOneWidget);
      expect(find.text('CCS2 · 60 kW DC at this station'), findsNothing, reason: 'no connector chosen, so no plug name');
      expect(find.text('60 kW DC at this station'), findsOneWidget);
      // Nothing chosen yet: can't show an estimate.
      expect(t.widget<FilledButton>(find.byKey(const ValueKey('suggest-show'))).onPressed, isNull);
      await pickCar(t, 'Tata Nexon.ev 45 kWh');
      expect(find.text('45 kWh battery · AC up to 7.2 kW · DC fast charging up to 60 kW'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('suggest-show')));
      await settle(t);

      expect(find.byKey(const ValueKey('suggestion-banner')), findsOneWidget);
      expect(find.text('Suggested: 1 h'), findsOneWidget);
      expect(find.text('20% → 80% · about 40 min of charging'), findsOneWidget);
      expect(find.textContaining('paid at the station'), findsOneWidget);
      // The duration box starts on the suggestion.
      expect(find.descendant(of: find.byKey(const ValueKey('duration-box')), matching: find.text('1 h')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('duration-box')));
      await settle(t);
      expect(find.text('1 h · 80% · suggested'), findsOneWidget);
      expect(find.text('30 min · 65%'), findsOneWidget);
      await t.tapAt(const Offset(5, 5));
      await settle(t);
      // Remembered on this device for next time.
      expect(store.vehicle()?.modelId, 'nexon45');
    });

    testWidgets('Skip shows the slot screen as before, with no suggestion', (t) async {
      await open(t);
      await t.tap(find.byKey(const ValueKey('suggest-skip')));
      await settle(t);
      expect(find.byKey(const ValueKey('suggestion-banner')), findsNothing);
      expect(find.text('30 min'), findsOneWidget);
    });

    testWidgets('no charging needed when the battery is already above the target', (t) async {
      await open(t);
      await pickCar(t, 'Tata Nexon.ev 45 kWh');
      // Charge up to: tap the 80% chip, then drag Battery now to the top.
      await t.drag(find.byType(Slider).first, const Offset(400, 0));
      await settle(t);
      expect(find.byKey(const ValueKey('no-charge')), findsOneWidget);
      expect(t.widget<FilledButton>(find.byKey(const ValueKey('suggest-show'))).onPressed, isNull);
    });

    testWidgets('next time the saved car is already chosen', (t) async {
      await store.setVehicle(windsor.copyWith(toPercent: 90));
      await open(t);
      expect(find.text('38 kWh battery · AC up to 7.4 kW · DC fast charging up to 45 kW'), findsOneWidget);
      expect(find.text('90%'), findsWidgets);
      expect(t.widget<FilledButton>(find.byKey(const ValueKey('suggest-show'))).onPressed, isNotNull);
    });

    testWidgets('a car not in the list can be entered by hand', (t) async {
      await open(t);
      await pickCar(t, 'Other car (enter battery size)');
      await t.enterText(find.byKey(const ValueKey('other-kwh')), '29.2');
      await settle(t);
      await t.ensureVisible(find.byKey(const ValueKey('suggest-show')));
      await settle(t);
      await t.tap(find.byKey(const ValueKey('suggest-show')));
      await settle(t);
      expect(find.text('How much charge do you need?'), findsNothing);
      expect(find.text('Approximate: typical charging speeds used.'), findsOneWidget);
      expect(store.vehicle()?.batteryKwh, 29.2);
    });

    testWidgets('Units tab: 20 units suggests 30 min and shows units on each length', (t) async {
      await open(t);
      await pickCar(t, 'Tata Nexon.ev 45 kWh');
      await t.tap(find.byKey(const ValueKey('goal-units')));
      await settle(t);
      expect(t.widget<FilledButton>(find.byKey(const ValueKey('suggest-show'))).onPressed, isNull, reason: 'no units yet');
      await t.enterText(find.byKey(const ValueKey('units-field')), '20');
      await settle(t);
      expect(find.text('Battery 20% → about 60%'), findsOneWidget);
      await t.ensureVisible(find.byKey(const ValueKey('suggest-show')));
      await t.tap(find.byKey(const ValueKey('suggest-show')));
      await settle(t);
      expect(find.text('Suggested: 30 min'), findsOneWidget);
      expect(find.text('20 units'), findsOneWidget);
      expect(find.text('About ₹360 for charging, paid at the station'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('duration-box')));
      await settle(t);
      expect(find.text('30 min · 20 units · suggested'), findsOneWidget);
      await t.tapAt(const Offset(5, 5));
      await settle(t);
      expect(store.vehicle()?.goal, ChargeGoal.units);
      expect(store.vehicle()?.units, 20);
    });

    testWidgets('Amount tab: ₹500 at ₹18 a unit is about 27.8 units, so 1 h', (t) async {
      await open(t);
      await pickCar(t, 'Tata Nexon.ev 45 kWh');
      await t.tap(find.byKey(const ValueKey('goal-amount')));
      await settle(t);
      await t.tap(find.text('₹500'));
      await settle(t);
      expect(find.text('About 27.8 units at ₹18 per unit · Battery 20% → about 76%'), findsOneWidget);
      await t.ensureVisible(find.byKey(const ValueKey('suggest-show')));
      await t.tap(find.byKey(const ValueKey('suggest-show')));
      await settle(t);
      expect(find.text('Suggested: 1 h'), findsOneWidget);
      expect(find.text('₹500 ≈ 27.8 units'), findsOneWidget);
      expect(find.text('About ₹500 for charging, paid at the station'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('duration-box')));
      await settle(t);
      expect(find.text('1 h · ₹500 · suggested'), findsOneWidget);
      await t.tapAt(const Offset(5, 5));
      await settle(t);
      // Next time the Amount tab opens with ₹500.
      expect(store.vehicle()?.goal, ChargeGoal.amount);
      expect(store.vehicle()?.amountRupees, 500);
    });

    testWidgets('more units or money than the battery takes: no estimate, the most it takes is offered', (t) async {
      await open(t);
      await pickCar(t, 'Tata Nexon.ev 45 kWh');
      await t.tap(find.byKey(const ValueKey('goal-units')));
      await settle(t);
      // 20% -> 100% of 45 kWh is 36 kWh, 39.6 units with losses.
      await t.enterText(find.byKey(const ValueKey('units-field')), '60');
      await settle(t);
      expect(find.byKey(const ValueKey('goal-over-max')), findsOneWidget);
      expect(find.text('From 20% to full (100%) takes about 39.6 units. Lower the units to see the estimate.'), findsOneWidget);
      expect(t.widget<FilledButton>(find.byKey(const ValueKey('suggest-show'))).onPressed, isNull);
      await t.ensureVisible(find.byKey(const ValueKey('goal-use-max')));
      await t.tap(find.byKey(const ValueKey('goal-use-max')));
      await settle(t);
      expect(find.byKey(const ValueKey('goal-over-max')), findsNothing);
      expect(find.text('Battery 20% → about 100%'), findsOneWidget);
      expect(t.widget<FilledButton>(find.byKey(const ValueKey('suggest-show'))).onPressed, isNotNull);

      // Amount: ₹1000 at ₹18 is 55.6 units, more than 39.6 (about ₹712).
      await t.tap(find.byKey(const ValueKey('goal-amount')));
      await settle(t);
      await t.tap(find.text('₹1000'));
      await settle(t);
      expect(find.text('From 20% to full (100%) takes about 39.6 units, about ₹712. Lower the amount to see the estimate.'), findsOneWidget);
      expect(t.widget<FilledButton>(find.byKey(const ValueKey('suggest-show'))).onPressed, isNull);
      await t.ensureVisible(find.text('Use ₹712 (charge to 100%)'));
      await t.tap(find.text('Use ₹712 (charge to 100%)'));
      await settle(t);
      expect(t.widget<FilledButton>(find.byKey(const ValueKey('suggest-show'))).onPressed, isNotNull);
    });

    testWidgets('a time where only a shorter slot fits offers a choice', (t) async {
      await open(t);
      await pickCar(t, 'Tata Nexon.ev 45 kWh');
      await t.tap(find.byKey(const ValueKey('suggest-show')));
      await settle(t);
      // 1 h from 9:30 runs into the 10:00 booking.
      await t.ensureVisible(find.text('9:30 am'));
      await settle(t);
      await t.tap(find.text('9:30 am'));
      await settle(t);
      expect(find.text("1 h isn't free at 9:30 am"), findsOneWidget);
      expect(find.textContaining('Keep your time · reaches about 65%'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('shorter-0')));
      await settle(t);
      expect(find.descendant(of: find.byKey(const ValueKey('duration-box')), matching: find.text('30 min')), findsOneWidget);
      expect(find.text('With 30 min: about 65%'), findsOneWidget);
    });
  });
}
