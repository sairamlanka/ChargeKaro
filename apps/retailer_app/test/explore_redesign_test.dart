import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:retailer_app/data/local_store.dart';
import 'package:retailer_app/data/location_service.dart';
import 'package:retailer_app/data/models.dart';
import 'package:retailer_app/state/providers.dart';
import 'package:retailer_app/ui/explore/explore_screen.dart';

import 'support.dart';

void main() {
  setUpAll(() => registerFallbackValue(DateTime.utc(2000)));

  late LocalStore store;
  setUp(() async {
    store = await LocalStore.memory();
    // Connector question already answered.
    await store.setConnectorChoice(null);
  });

  MockRepo nearbyRepo() {
    final repo = mockRepo();
    final next = DateTime.now().toUtc().add(const Duration(hours: 2)).toIso8601String();
    when(() => repo.searchStations(any(), any(), any())).thenAnswer((_) async => SearchResult.fromJson({
          'in_service_area': true,
          'radius_km': 5,
          'stations': [
            {
              ...stationJson(),
              'name': 'Green Volt LB Nagar',
              'connector_types': ['ccs2', 'type2_ac'],
              'points': {'total': 2, 'available': 2, 'in_use': 0, 'unavailable': 0},
              'next_available': {'start_at': next, 'charging_point_id': 'p1', 'charging_point_code': 'A1'},
            },
          ],
        }));
    when(() => repo.drivingDistances(any(), any(), any())).thenAnswer((_) async => const <String, DrivingDistance>{});
    return repo;
  }

  Future<void> showNearby(WidgetTester t, {Locale locale = const Locale('en')}) async {
    usePhone(t); // 360 dp wide: no overflow anywhere
    await t.pumpWidget(harness(store: store, locale: locale, overrides: [
      retailRepositoryProvider.overrideWithValue(nearbyRepo()),
      locationServiceProvider.overrideWithValue(FakeLocation(LocationFound(17.45, 78.39, accuracyMeters: 20, timestamp: DateTime.now()))),
    ], child: const ExploreScreen()));
    await settle(t);
    // The Near Me tab (works in any language).
    await t.tap(find.byIcon(Icons.my_location_rounded).first);
    await settle(t);
  }

  testWidgets('header, search card, mode bar and pills are laid out at 360 dp', (t) async {
    await showNearby(t);
    expect(find.text('ChargeKaro'), findsOneWidget);
    expect(find.byKey(const ValueKey('notification-bell')), findsOneWidget);
    // With stations listed the header is compact: no photo or headline.
    expect(find.text('Find EV Chargers\nNear You'), findsNothing);
    expect(find.text('Your location'), findsWidgets);
    expect(find.text('Update Location'), findsOneWidget);
    for (final label in ['Route', 'Near Me', 'Plug-in', 'All', '5 km', 'Nearest']) {
      expect(find.text(label), findsWidgets, reason: label);
    }
    expect(find.text('Charging Stations (1)'), findsOneWidget);
    // Only the header, search card and Route / Near Me / Plug-in stay put;
    // filters and the list scroll together.
    final scroll = find.byKey(const ValueKey('explore-results-scroll'));
    expect(find.descendant(of: scroll, matching: find.byKey(const ValueKey('radius-pill'))), findsOneWidget);
    expect(find.descendant(of: scroll, matching: find.byKey(const ValueKey('advance-toggle'))), findsNothing);
    expect(find.text('View on Map'), findsOneWidget);
    // Equal-height pills.
    final h = [
      t.getSize(find.byKey(const ValueKey('connector-pill'))).height,
      t.getSize(find.byKey(const ValueKey('radius-pill'))).height,
      t.getSize(find.byKey(const ValueKey('sort-pill'))).height,
      t.getSize(find.byKey(const ValueKey('filters-pill'))).height,
    ];
    expect(h.toSet().length, 1, reason: 'pills: $h');
    // Only the stations scroll: location, mode bar and filters stay put.
    final before = t.getTopLeft(find.byKey(const ValueKey('sort-pill')));
    final mode = t.getTopLeft(find.text('Near Me').first);
    await t.drag(find.byKey(const ValueKey('explore-results-scroll')), const Offset(0, -300));
    await settle(t);
    expect(t.getTopLeft(find.byKey(const ValueKey('sort-pill'))), before);
    expect(t.getTopLeft(find.text('Near Me').first), mode);
  });

  testWidgets('station card: name, distance with a directions button, facilities and power only', (t) async {
    await showNearby(t);
    await t.scrollUntilVisible(find.text('Green Volt LB Nagar'), 200, scrollable: find.byType(Scrollable).first);
    await settle(t);
    expect(find.byKey(const ValueKey('card-directions')), findsOneWidget);
    expect(find.text('Up to 60 kW'), findsOneWidget);
    // No availability row and no buttons: tapping the card goes on.
    for (final gone in ['Available now', 'Walk-in charging', 'Chargers available', 'Next available slot', 'View slots', 'Directions', 'Start charging', 'Book slot']) {
      expect(find.text(gone), findsNothing, reason: gone);
    }
    expect(find.textContaining('free'), findsNothing);
    expect(find.text('CCS2'), findsNothing);
    // Plug-in starts on (walk-in); turning it off books ahead. Remembered
    // on the device.
    expect(find.byIcon(Icons.power_rounded), findsOneWidget, reason: 'plug on the switch thumb');
    await t.tap(find.byKey(const ValueKey('advance-toggle')));
    await t.pump(const Duration(milliseconds: 300));
    // A short "Switching…" pause before the mode changes.
    expect(find.byKey(const ValueKey('mode-switching')), findsOneWidget);
    expect(store.advanceBooking(), isFalse);
    await settle(t);
    expect(find.byKey(const ValueKey('mode-switching')), findsNothing);
    expect(store.advanceBooking(), isTrue);
    expect(find.byIcon(Icons.power_off_rounded), findsOneWidget, reason: 'unplugged thumb when off');
  });

  testWidgets('Telugu at 360 dp: no overflow', (t) async {
    await showNearby(t, locale: const Locale('te'));
    expect(find.text('ఛార్జింగ్ స్టేషన్లు (1)'), findsOneWidget);
  });

  testWidgets('Along My Route: From, swap, To and Find Chargers', (t) async {
    usePhone(t);
    await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(mockRepo())], child: const ExploreScreen()));
    await settle(t);
    await t.tap(find.text('Route').first);
    await settle(t);
    expect(find.text('From'), findsOneWidget);
    expect(find.text('To'), findsOneWidget);
    expect(find.text('Where are you going?'), findsOneWidget);
    expect(find.text('Find Chargers'), findsOneWidget);
    expect(find.text('Find EV Chargers\non Your Route'), findsOneWidget);
    final swap = t.widget<IconButton>(find.byKey(const ValueKey('swap-trip')));
    expect(swap.onPressed, isNull, reason: 'nothing to swap before a trip is chosen');
  });
}
