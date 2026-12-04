import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:retailer_app/data/connector_groups.dart';
import 'package:retailer_app/data/local_store.dart';
import 'package:retailer_app/data/models.dart';
import 'package:retailer_app/state/booking_flow.dart';
import 'package:retailer_app/state/providers.dart';
import 'package:retailer_app/ui/booking/reserve.dart';
import 'package:retailer_app/ui/station/connector_pick_screen.dart';
import 'package:retailer_app/ui/station/walk_in_screen.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';

import 'support.dart';

/// A station with a free CCS2 charger (60 kW, ₹18/unit) and a busy Type 2.
Map<String, Object?> twoConnectorStation() {
  final j = stationJson();
  j['points_detail'] = [
    {
      'id': 'p1',
      'code': 'A1',
      'current_type': 'dc',
      'max_power_kw': 60,
      'operational_status': 'available',
      'bookable': true,
      'max_booking_minutes': 120,
      'price_per_kwh_paise': 1800,
      'connectors': [
        {'number': 1, 'type': 'ccs2', 'max_power_kw': 60},
      ],
    },
    {
      'id': 'p2',
      'code': 'B1',
      'current_type': 'ac',
      'max_power_kw': 7.4,
      'operational_status': 'in_use',
      'bookable': true,
      'max_booking_minutes': 120,
      'connectors': [
        {'number': 1, 'type': 'type2_ac', 'max_power_kw': 7.4},
      ],
    },
  ];
  return j;
}

void main() {
  setUpAll(() => registerFallbackValue(DateTime.utc(2000)));

  group('what a walk-in charge comes to', () {
    WalkInQuote? q(ChargeBy by, double v) =>
        WalkInQuote.of(by, v, kw: 30, price: const Money(1800), step: 30, minMinutes: 30, maxMinutes: 120);

    test('time: units and cost at the charging speed', () {
      final r = q(ChargeBy.time, 60)!;
      expect(r.minutes, 60);
      expect(r.units, 30);
      expect(r.cost, const Money(54000));
    });

    test('units: time rounded up to the station step', () {
      final r = q(ChargeBy.units, 20)!;
      expect(r.neededMinutes, 40);
      expect(r.minutes, 60);
      expect(r.units, 20);
      expect(r.cost, const Money(36000));
    });

    test('amount: buys units at the price; the cost is the amount', () {
      final r = q(ChargeBy.amount, 540)!;
      expect(r.units, closeTo(30, 0.001));
      expect(r.minutes, 60);
      expect(r.cost, const Money(54000));
    });

    test('percentage: the units worked out for the car; cost by the unit', () {
      final r = WalkInQuote.of(ChargeBy.percent, 80, kw: 30, price: const Money(1800), step: 30, minMinutes: 30, maxMinutes: 120, kwh: 24.3)!;
      expect(r.units, 24.3);
      expect(r.minutes, 60);
      expect(r.cost, const Money(43700), reason: '24.3 x 18 = 437.40, whole rupees');
      expect(WalkInQuote.of(ChargeBy.percent, 80, kw: 30, price: const Money(1800), step: 30, minMinutes: 30, maxMinutes: 120), isNull,
          reason: 'no car, no units');
    });

    test('more than the station allows is capped at its longest', () {
      final r = q(ChargeBy.units, 100)!;
      expect(r.capped, isTrue);
      expect(r.minutes, 120);
      expect(r.units, 60);
    });

    test('nothing to charge, or an amount without a price', () {
      expect(q(ChargeBy.units, 0), isNull);
      expect(WalkInQuote.of(ChargeBy.amount, 500, kw: 30, price: null, step: 30, minMinutes: 30, maxMinutes: 120), isNull);
    });
  });

  test('connectors are grouped with their chargers; free counts use live status', () {
    final groups = connectorGroups(StationDetail.fromJson(twoConnectorStation()));
    expect(groups.map((g) => g.type.wire), ['ccs2', 'type2_ac']);
    expect(groups[0].freeNow.length, 1);
    expect(groups[0].maxPowerKw, 60);
    expect(groups[0].walkInPrice, const Money(1800));
    expect(groups[1].freeNow, isEmpty);
    expect(groups[1].priceRange, isNull);
  });

  group('screens', () {
    late LocalStore store;
    late MockRepo repo;
    setUp(() async {
      store = await LocalStore.memory();
      repo = mockRepo();
      when(() => repo.station('st1', lat: any(named: 'lat'), lng: any(named: 'lng'))).thenAnswer((_) async => StationDetail.fromJson(twoConnectorStation()));
    });

    GoRouter router({required bool walkIn}) => GoRouter(initialLocation: '/c', routes: [
          GoRoute(path: '/c', builder: (_, _) => ConnectorPickScreen(stationId: 'st1', walkIn: walkIn)),
          GoRoute(path: '/station/:id/walk-in', builder: (_, s) => WalkInScreen(stationId: s.pathParameters['id']!, connector: s.uri.queryParameters['connector'])),
          GoRoute(path: '/station/:id', builder: (_, s) => Text('slots ${s.uri}')),
          GoRoute(path: '/sign-in', builder: (_, s) => Text('sign-in page ${s.uri}')),
        ]);

    testWidgets('walk-in: connector, then units or amount, then sign in to pay', (t) async {
      usePhone(t);
      await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)], router: router(walkIn: true)));
      await settle(t);
      expect(find.text('Charger'), findsOneWidget);
      expect(find.text('DC Charger'), findsOneWidget);
      expect(find.text('AC Charger'), findsOneWidget);
      expect(find.text('₹18/unit'), findsOneWidget);
      expect(find.text('₹ at station'), findsOneWidget);
      // A busy connector explains itself instead of going on.
      await t.ensureVisible(find.byKey(const ValueKey('connector-type2_ac')));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('connector-type2_ac')));
      await t.pump();
      expect(find.textContaining('This connector is in use right now'), findsOneWidget);
      await settle(t);

      await t.ensureVisible(find.byKey(const ValueKey('connector-ccs2')));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('connector-ccs2')));
      await settle(t);
      expect(find.text('Charge your EV'), findsOneWidget);
      // Percentage first: without a car there are no units yet.
      expect(find.text('Choose your car so we can work out the units for this percentage.'), findsOneWidget);
      expect(t.widget<FilledButton>(find.byKey(const ValueKey('walkin-start'))).onPressed, isNull, reason: 'no car yet');

      await t.tap(find.text('Units'));
      await settle(t);
      expect(t.widget<FilledButton>(find.byKey(const ValueKey('walkin-start'))).onPressed, isNull, reason: 'nothing entered yet');
      await t.enterText(find.byKey(const ValueKey('walkin-units')), '20');
      await settle(t);
      expect(t.widget<Text>(find.byKey(const ValueKey('walkin-kwh'))).data, '20 kWh');
      // The charger has a price: the bill is paid now with the booking fee.
      expect(t.widget<Text>(find.byKey(const ValueKey('walkin-bill'))).data, '₹360');
      expect(t.widget<Text>(find.byKey(const ValueKey('walkin-total'))).data, '₹372');
      expect(find.text('Pay ₹372'), findsOneWidget);
      expect(find.textContaining('The station starts charging once your payment is confirmed', skipOffstage: false), findsOneWidget);

      await t.tap(find.text('Amount'));
      await settle(t);
      await t.enterText(find.byKey(const ValueKey('walkin-amount')), '540');
      await settle(t);
      expect(t.widget<Text>(find.byKey(const ValueKey('walkin-kwh'))).data, '30 kWh');
      expect(t.widget<Text>(find.byKey(const ValueKey('walkin-bill'))).data, '₹540');
      expect(find.text('Pay ₹552'), findsOneWidget);

      await t.tap(find.byKey(const ValueKey('walkin-start')));
      await settle(t);
      expect(find.text('sign-in page /sign-in?for=booking'), findsOneWidget);
      final draft = BookingDraft.fromJson(store.draft()!);
      expect(draft.connector, 'ccs2');
      expect(draft.walkIn!.by, ChargeBy.amount);
      expect(draft.walkIn!.value, 540);
      expect(draft.walkIn!.minutes, 60);
      expect(draft.displayedFeePaise, 1200);
    });

    testWidgets('walk-in by percentage: saved car, battery now and target make the units and the bill', (t) async {
      usePhone(t);
      await store.setVehicle(const VehicleProfile(batteryKwh: 40, fromPercent: 20, toPercent: 80, name: 'Test EV'));
      await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)], router: router(walkIn: true)));
      await settle(t);
      await t.ensureVisible(find.byKey(const ValueKey('connector-ccs2')));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('connector-ccs2')));
      await settle(t);
      expect(find.textContaining('Test EV'), findsOneWidget);
      // 20% -> 80% of 40 kWh = 24 kWh x ₹18 = ₹432, + ₹12 fee.
      expect(t.widget<Text>(find.byKey(const ValueKey('walkin-kwh'))).data, '24 kWh');
      expect(t.widget<Text>(find.byKey(const ValueKey('walkin-bill'))).data, '₹432');
      expect(find.text('Pay ₹444'), findsOneWidget);
      await t.ensureVisible(find.byKey(const ValueKey('walkin-to-100')));
      await t.tap(find.byKey(const ValueKey('walkin-to-100')));
      await settle(t);
      expect(t.widget<Text>(find.byKey(const ValueKey('walkin-kwh'))).data, '32 kWh');
      await t.tap(find.byKey(const ValueKey('walkin-start')));
      await settle(t);
      final draft = BookingDraft.fromJson(store.draft()!);
      expect(draft.walkIn!.by, ChargeBy.percent);
      expect(draft.walkIn!.value, 100);
      expect(draft.walkIn!.kwh, 32);
    });

    testWidgets('station page: filters, Details and Reviews tabs, Charge now', (t) async {
      usePhone(t);
      when(() => repo.stationReviews('st1')).thenAnswer((_) async => StationReviews.fromJson({
            'average': 4.5,
            'count': 2,
            'stars': {'5': 1, '4': 1},
            'recent': [
              {'rating': 5, 'name': 'Ravi', 'comment': 'Fast charger', 'created_at': DateTime.now().subtract(const Duration(days: 2)).toUtc().toIso8601String()},
            ],
          }));
      await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)], router: router(walkIn: true)));
      await settle(t);
      expect(find.byKey(const ValueKey('station-rating')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('filter-dc')));
      await settle(t);
      expect(find.text('AC Charger'), findsNothing);
      expect(find.text('DC Charger'), findsOneWidget);
      await t.enterText(find.byKey(const ValueKey('charger-search')), 'zzz');
      await settle(t);
      expect(find.textContaining('No chargers match'), findsOneWidget);

      await t.ensureVisible(find.text('Details'));
      await t.pump();
      await t.tap(find.text('Details'));
      await settle(t);
      await t.ensureVisible(find.text('Connectors & capacity'));
      await t.pump();
      expect(find.text('Connectors & capacity'), findsOneWidget);
      expect(find.byKey(const ValueKey('details-directions')), findsOneWidget);

      t.state<ScrollableState>(find.byType(Scrollable).first).position.jumpTo(0);
      await t.pump();
      await t.tap(find.text('Reviews'));
      await settle(t);
      expect(find.byKey(const ValueKey('reviews-summary')), findsOneWidget);
      await t.ensureVisible(find.text('Fast charger'));
      await t.pump();
      expect(find.text('Fast charger'), findsOneWidget);

      // Charge now takes the free connector.
      await t.tap(find.byKey(const ValueKey('station-continue')));
      await settle(t);
      expect(find.text('Charge your EV'), findsOneWidget);
      expect(find.text('CCS2'), findsWidgets);
    });

    testWidgets('advance: a connector opens its free times', (t) async {
      usePhone(t);
      await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)], router: router(walkIn: false)));
      await settle(t);
      // Busy now is fine for booking ahead.
      await t.ensureVisible(find.byKey(const ValueKey('connector-type2_ac')));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('connector-type2_ac')));
      await settle(t);
      expect(find.textContaining('slots /station/st1?connector=type2_ac'), findsOneWidget);
    });
  });

  test('slots count only connectors open for advance booking', () {
    final j = twoConnectorStation();
    final points = (j['points_detail'] as List).cast<Map<String, Object?>>();
    ((points[1]['connectors'] as List).first as Map<String, Object?>)['advance_booking'] = false;
    final grid = SlotGrid.fromJson({
      'station_id': 'st1',
      'date': '2026-11-24',
      'points': [for (final p in points) {...p, 'cells': <Object>[]}],
    });
    expect(grid.points[0].point.bookable, isTrue);
    expect(grid.points[1].point.bookable, isFalse);
    expect(grid.points[1].point.unavailableReason, 'walk_in_only');
    // Servers without the switch: every connector counts.
    expect(ConnectorInfo.fromJson(Json.of({'type': 'ccs2'})).advance, isTrue);
  });

  group('advance off for a connector', () {
    late LocalStore store;
    late MockRepo repo;
    setUp(() async {
      store = await LocalStore.memory();
      repo = mockRepo();
      final j = twoConnectorStation();
      for (final p in (j['points_detail'] as List).cast<Map<String, Object?>>()) {
        for (final c in (p['connectors'] as List).cast<Map<String, Object?>>()) {
          c['advance_booking'] = c['type'] == 'ccs2';
        }
      }
      when(() => repo.station('st1', lat: any(named: 'lat'), lng: any(named: 'lng'))).thenAnswer((_) async => StationDetail.fromJson(j));
    });

    GoRouter router() => GoRouter(initialLocation: '/c', routes: [
          GoRoute(path: '/c', builder: (_, _) => const ConnectorPickScreen(stationId: 'st1', walkIn: false)),
          GoRoute(path: '/station/:id', builder: (_, s) => Text('slots ${s.uri}')),
          GoRoute(path: '/station/:id/connectors', builder: (_, s) => Text('connectors ${s.uri}')),
        ]);

    testWidgets('a walk-in-only connector says so and offers charging now', (t) async {
      usePhone(t);
      await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)], router: router()));
      await settle(t);
      expect(find.text('Plug-in only'), findsOneWidget);
      await t.ensureVisible(find.byKey(const ValueKey('connector-type2_ac')));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('connector-type2_ac')));
      await t.pump();
      expect(find.textContaining('Advance booking is not open for this connector'), findsOneWidget);
      await settle(t);
      // Book slot picks the connector that is open.
      t.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger)).removeCurrentSnackBar();
      await settle(t);
      await t.tap(find.byKey(const ValueKey('station-continue')));
      await settle(t);
      expect(find.textContaining('slots /station/st1?connector=ccs2'), findsOneWidget);
    });
  });

  test('a walk-in draft is held with create_walk_in_hold, not a slot', () async {
    final repo = mockRepo(userId: 'u1', phone: '+919876543210');
    when(() => repo.createWalkInHold(
          stationId: any(named: 'stationId'),
          minutes: any(named: 'minutes'),
          idempotencyKey: any(named: 'idempotencyKey'),
          chargeBy: any(named: 'chargeBy'),
          chargeValue: any(named: 'chargeValue'),
          chargeKwh: any(named: 'chargeKwh'),
          connector: any(named: 'connector'),
          vehicleLabel: any(named: 'vehicleLabel'),
        )).thenThrow(const AppFailure(FailureKind.conflict, 'station_full', 'full'));
    final now = DateTime.now().toUtc();
    final d = BookingDraft(
      stationId: 'st1',
      stationName: 'Green Volt',
      stationAddress: '',
      latitude: 0,
      longitude: 0,
      connector: 'ccs2',
      connectorLabel: 'CCS2',
      start: now,
      end: now.add(const Duration(minutes: 60)),
      displayedFeePaise: 1200,
      idempotencyKey: 'rt-0123456789',
      updatedAt: now,
      walkIn: const WalkInCharge(by: ChargeBy.units, value: 20, minutes: 60),
    );
    await expectLater(holdForDraft(repo, d), throwsA(isA<AppFailure>()));
    verify(() => repo.createWalkInHold(
          stationId: 'st1',
          minutes: 60,
          idempotencyKey: 'rt-0123456789',
          chargeBy: 'units',
          chargeValue: 20,
          chargeKwh: null,
          connector: 'ccs2',
          vehicleLabel: null,
        )).called(1);
    verifyNever(() => repo.createHold(
          stationId: any(named: 'stationId'),
          start: any(named: 'start'),
          end: any(named: 'end'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ));
  });
}
