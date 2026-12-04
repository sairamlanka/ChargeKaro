import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:retailer_app/data/local_store.dart';
import 'package:retailer_app/data/location_service.dart';
import 'package:retailer_app/data/models.dart';
import 'package:retailer_app/state/providers.dart';
import 'package:retailer_app/ui/assist/assist_home_screen.dart';
import 'package:retailer_app/ui/assist/assist_request_screen.dart';
import 'package:retailer_app/ui/assist/assist_track_screen.dart';
import 'package:retailer_app/ui/common/widgets.dart';
import 'package:retailer_app/ui/explore/explore_screen.dart';
import 'package:retailer_app/ui/explore/stations_map_tab.dart';
import 'package:retailer_app/ui/station/slots_screen.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';

import 'support.dart';

class MockAssist extends Mock implements AssistanceRepository {}

Map<String, Object?> _request({
  String status = 'searching',
  Map<String, Object?>? garage,
  int? eta,
  Map<String, Object?>? garageLocation,
  List<Map<String, Object?>> events = const [],
}) =>
    {
      'id': 'req1',
      'reference': 'RSA-2611-0042',
      'status': status,
      'breakdown_type': 'battery_issue',
      'latitude': 17.45,
      'longitude': 78.39,
      'address_text': 'Madhapur, Hyderabad',
      'search_radius_km': 5,
      'round': 1,
      'seconds_left': 45,
      'round_expires_at': DateTime.now().toUtc().add(const Duration(seconds: 45)).toIso8601String(),
      'garages_notified': 3,
      'garages_pending': 3,
      'created_at': DateTime.now().toUtc().subtract(const Duration(minutes: 5)).toIso8601String(),
      'accepted_at': garage == null ? null : DateTime.now().toUtc().subtract(const Duration(minutes: 2)).toIso8601String(),
      'garage': ?garage,
      'eta_minutes': eta,
      'garage_location': garageLocation,
      'events': events,
    };

const _garage = {
  'id': 'g1',
  'name': 'Volt Rescue Garage',
  'contact_phone': '+919876543210',
  'address': 'Kondapur',
  'latitude': 17.46,
  'longitude': 78.36,
  'avg_rating': null,
  'rating_count': 0,
};

void main() {
  setUpAll(() {
    registerFallbackValue(DateTime.utc(2000));
    registerFallbackValue(BreakdownType.other);
  });

  late LocalStore store;
  setUp(() async {
    store = await LocalStore.memory();
    await store.setConnectorChoice(null);
  });

  group('Station card', () {
    testWidgets('shows one distance: by road with the time, else ≈ straight line', (t) async {
      usePhone(t);
      final s = StationSummary.fromJson({...stationJson(), 'name': 'A very long station name that needs two lines to show fully', 'distance_km': 0.8});
      Widget card({DrivingDistance? driving}) => harness(
            store: store,
            overrides: const [],
            child: Scaffold(body: ListView(children: [StationCard(station: s, onOpen: () {}, driving: driving)])),
          );
      await t.pumpWidget(card());
      await settle(t);
      expect(find.text('~800 m'), findsOneWidget);
      expect(find.text('straight line'), findsNothing);
      // Long names get up to three lines.
      final name = t.widget<Text>(find.text(s.name));
      expect(name.maxLines, 3);

      await t.pumpWidget(card(driving: const DrivingDistance(distanceKm: 5.4, durationMinutes: 8)));
      await settle(t);
      expect(find.byKey(const ValueKey('card-distance')), findsOneWidget);
      expect(find.text('5.4 km'), findsOneWidget);
      expect(find.text('8 min'), findsOneWidget);
      expect(find.text('~800 m'), findsNothing);
    });
  });

  group('Map tab', () {
    testWidgets('shows onboarded stations; a pin opens the station card', (t) async {
      usePhone(t);
      final repo = mockRepo();
      when(() => repo.mapStations()).thenAnswer((_) async => const [
            MapStation(id: 'st1', name: 'Green Volt LB Nagar', latitude: 17.35, longitude: 78.55, city: 'Hyderabad'),
            MapStation(id: 'st2', name: 'Far Away Charge', latitude: 13.0, longitude: 77.6, city: 'Bengaluru'),
          ]);
      // The map is its own tab in the bottom bar now.
      final router = GoRouter(routes: [
        GoRoute(path: '/', builder: (_, _) => const StationsMapTab()),
        GoRoute(
          path: '/station/:id/connectors',
          builder: (_, s) => Scaffold(body: Text('connectors ${s.pathParameters['id']} ${s.uri.queryParameters['mode']}')),
        ),
      ]);
      await t.pumpWidget(harness(store: store, router: router, overrides: [retailRepositoryProvider.overrideWithValue(repo)]));
      await settle(t);
      verify(() => repo.mapStations()).called(1);
      expect(find.text('Charge Smarter. Go Further.'), findsOneWidget);
      expect(find.text('Search location or charging station'), findsOneWidget);
      expect(find.text('ChargeKaro Onboarded Station'), findsOneWidget);

      // Search by name: the map moves there and the station card opens.
      await t.enterText(find.byKey(const ValueKey('map-search')), 'green volt');
      await t.testTextInput.receiveAction(TextInputAction.search);
      await settle(t);
      expect(find.text('Green Volt LB Nagar'), findsOneWidget);
      // Walk-in (Advance off): Start charging goes to the connector step.
      expect(find.text('Start charging'), findsOneWidget);
      expect(find.text('Directions'), findsOneWidget);
      await t.tap(find.text('Start charging'));
      await settle(t);
      expect(find.text('connectors st1 walkin'), findsOneWidget);
    });
  });

  group('Roadside assistance', () {
    late MockRepo repo;
    late MockAssist assist;
    setUp(() {
      repo = mockRepo(userId: 'u1', phone: '+919999999999');
      when(() => repo.profile()).thenAnswer((_) async => null);
      when(() => repo.areaName(any(), any())).thenAnswer((_) async => 'Madhapur, Hyderabad');
      assist = MockAssist();
      when(() => assist.myRequest(any())).thenAnswer((_) async => null);
      when(() => assist.myRequest()).thenAnswer((_) async => null);
      when(() => assist.requestChanges(any())).thenAnswer((_) => const Stream<void>.empty());
    });

    GoRouter router() => GoRouter(routes: [
          GoRoute(path: '/', builder: (_, _) => const AssistHomeScreen()),
          GoRoute(path: '/assist/request', builder: (_, _) => const AssistRequestScreen()),
          GoRoute(path: '/assist/pick', builder: (_, _) => const AssistPickScreen()),
          GoRoute(path: '/assist/history', builder: (_, _) => const AssistHistoryScreen()),
          GoRoute(path: '/assist/r/:id', builder: (_, s) => AssistTrackScreen(requestId: s.pathParameters['id']!)),
          GoRoute(path: '/help', builder: (_, _) => const Scaffold(body: Text('help'))),
        ]);

    Widget app(LocationOutcome location, {GoRouter? r}) => harness(store: store, router: r ?? router(), overrides: [
          retailRepositoryProvider.overrideWithValue(repo),
          assistanceRepositoryProvider.overrideWithValue(assist),
          locationServiceProvider.overrideWithValue(FakeLocation(location)),
        ]);

    testWidgets('home: hero, three steps, buttons and history with status chips at 360 dp', (t) async {
      usePhone(t);
      when(() => assist.myRequests()).thenAnswer((_) async => [
            AssistanceRequest.fromJson(_request(status: 'completed', garage: _garage)),
            AssistanceRequest.fromJson({..._request(status: 'cancelled_by_customer'), 'id': 'req2', 'breakdown_type': 'towing'}),
          ]);
      await t.pumpWidget(app(LocationFound(17.45, 78.39, accuracyMeters: 20, timestamp: DateTime.now())));
      await settle(t);
      expect(find.text('Roadside\nAssistance'), findsOneWidget);
      expect(find.text('EV breakdown? Get quick help from our verified service partners.'), findsOneWidget);
      for (final s in ['Share Location', 'Describe Issue', 'Get Assistance', 'Need Assistance Now', 'Call Support']) {
        expect(find.text(s), findsOneWidget, reason: s);
      }
      await t.scrollUntilVisible(find.text('Needs towing'), 200, scrollable: find.byType(Scrollable).first);
      expect(find.text('Previous Service History'), findsOneWidget);
      expect(find.text('Battery problem'), findsOneWidget);
      expect(find.text('Completed'), findsOneWidget);
      expect(find.text('Cancelled'), findsOneWidget);
      expect(find.text('View All'), findsOneWidget);
    });

    testWidgets('Need Assistance Now with GPS off asks to turn it on; nothing is sent', (t) async {
      usePhone(t);
      when(() => assist.myRequests()).thenAnswer((_) async => const []);
      final loc = FakeLocation(const LocationFailed(LocationProblem.servicesOff));
      await t.pumpWidget(harness(store: store, router: router(), overrides: [
        retailRepositoryProvider.overrideWithValue(repo),
        assistanceRepositoryProvider.overrideWithValue(assist),
        locationServiceProvider.overrideWithValue(loc),
      ]));
      await settle(t);
      await t.tap(find.byKey(const ValueKey('assist-now')));
      await settle(t);
      expect(find.text('Turn on location'), findsOneWidget);
      expect(find.text('Set location on map'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('assist-loc-on')));
      await settle(t);
      expect(find.text('Turn on location, then tap Need Assistance Now again.'), findsOneWidget);
      expect(find.text('Tell us what happened?'), findsNothing);
    });

    testWidgets('location on: Details step with the issue grid, location and a 250-character note', (t) async {
      usePhone(t);
      when(() => assist.myRequests()).thenAnswer((_) async => const []);
      when(() => assist.createRequest(
            clientRequestId: any(named: 'clientRequestId'),
            breakdown: any(named: 'breakdown'),
            latitude: any(named: 'latitude'),
            longitude: any(named: 'longitude'),
            accuracyM: any(named: 'accuracyM'),
            locationSource: any(named: 'locationSource'),
            vehicleType: any(named: 'vehicleType'),
            vehicleMakeModel: any(named: 'vehicleMakeModel'),
            vehicleNumber: any(named: 'vehicleNumber'),
            description: any(named: 'description'),
            addressText: any(named: 'addressText'),
            landmark: any(named: 'landmark'),
            contactPhone: any(named: 'contactPhone'),
          )).thenAnswer((_) async => AssistanceRequest.fromJson(_request()));
      when(() => assist.myRequest('req1')).thenAnswer((_) async => AssistanceRequest.fromJson(_request()));
      await t.pumpWidget(app(LocationFound(17.45, 78.39, accuracyMeters: 20, timestamp: DateTime.now())));
      await settle(t);
      await t.tap(find.byKey(const ValueKey('assist-now')));
      await settle(t);

      expect(find.text('Tell us what happened?'), findsOneWidget);
      for (final s in ['Details', 'Searching', 'Assigned', 'Vehicle Breakdown', 'Battery Issue', 'Charging Issue', 'Towing Required', 'Other']) {
        expect(find.text(s), findsWidgets, reason: s);
      }
      expect(find.text('Madhapur, Hyderabad'), findsOneWidget);
      final find_ = t.widget<FilledButton>(find.byKey(const ValueKey('assist-find')));
      expect(find_.onPressed, isNull, reason: 'pick what happened first');
      await t.tap(find.byKey(const ValueKey('assist-type-battery_issue')));
      await settle(t);
      await t.scrollUntilVisible(find.byKey(const ValueKey('assist-note')), 200, scrollable: find.byType(Scrollable).first);
      await t.enterText(find.byKey(const ValueKey('assist-note')), 'Car stopped near the metro');
      await t.enterText(find.widgetWithText(TextFormField, 'Phone the garage can call'), '9876543210');
      await settle(t);
      expect(find.text('26/250'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('assist-find')));
      await settle(t);
      final captured = verify(() => assist.createRequest(
            clientRequestId: any(named: 'clientRequestId'),
            breakdown: captureAny(named: 'breakdown'),
            latitude: any(named: 'latitude'),
            longitude: any(named: 'longitude'),
            accuracyM: any(named: 'accuracyM'),
            locationSource: any(named: 'locationSource'),
            vehicleType: any(named: 'vehicleType'),
            vehicleMakeModel: any(named: 'vehicleMakeModel'),
            vehicleNumber: any(named: 'vehicleNumber'),
            description: captureAny(named: 'description'),
            addressText: captureAny(named: 'addressText'),
            landmark: any(named: 'landmark'),
            contactPhone: any(named: 'contactPhone'),
          )).captured;
      expect(captured, [BreakdownType.batteryIssue, 'Car stopped near the metro', 'Madhapur, Hyderabad']);
      // Searching step.
      expect(find.text('Finding Nearby Partners...'), findsOneWidget);
    });

    Future<void> track(WidgetTester t, Map<String, Object?> json) async {
      usePhone(t);
      when(() => assist.myRequests()).thenAnswer((_) async => const []);
      when(() => assist.myRequest('req1')).thenAnswer((_) async => AssistanceRequest.fromJson(json));
      final r = GoRouter(initialLocation: '/assist/r/req1', routes: router().configuration.routes);
      await t.pumpWidget(app(LocationFound(17.45, 78.39, accuracyMeters: 20, timestamp: DateTime.now()), r: r));
      await settle(t);
    }

    testWidgets('Searching: radar, garages notified within 5 km, cancel', (t) async {
      await track(t, _request());
      expect(find.text('Finding Nearby Partners...'), findsOneWidget);
      expect(find.text("We're notifying available garages within 5 km of your location."), findsOneWidget);
      expect(find.text('3 garages notified'), findsOneWidget);
      expect(find.text('Cancel request'), findsOneWidget);
    });

    testWidgets('Assigned: partner card with only real values, ETA when given, request ID', (t) async {
      await track(t, _request(status: 'accepted', garage: _garage));
      expect(find.text('Assistance Assigned!'), findsOneWidget);
      expect(find.text('Volt Rescue Garage'), findsOneWidget);
      expect(find.byIcon(Icons.verified_rounded), findsOneWidget);
      // No rating yet: none is shown (never made up).
      expect(find.byIcon(Icons.star_rounded), findsNothing);
      // No ETA from the garage yet.
      expect(find.text('Shared soon'), findsOneWidget);
      expect(find.text('Call Partner'), findsOneWidget);
      expect(find.text('Message'), findsOneWidget);
      await t.scrollUntilVisible(find.text('RSA-2611-0042'), 200, scrollable: find.byType(Scrollable).first);
      expect(find.text('Request ID'), findsOneWidget);
    });

    testWidgets('Assigned: shows the arrival time the garage gave', (t) async {
      await track(t, _request(status: 'accepted', garage: {..._garage, 'avg_rating': 4.6, 'rating_count': 12}, eta: 12));
      expect(find.text('12 min'), findsOneWidget);
      expect(find.byIcon(Icons.star_rounded), findsOneWidget);
    });

    testWidgets('In progress: live map, partner on the way, timeline', (t) async {
      await track(
        t,
        _request(
          status: 'on_the_way',
          garage: _garage,
          eta: 9,
          garageLocation: {'latitude': 17.455, 'longitude': 78.38, 'updated_at': DateTime.now().toUtc().toIso8601String()},
          events: [
            {'to_status': 'accepted', 'actor_kind': 'garage', 'created_at': DateTime.now().toUtc().subtract(const Duration(minutes: 2)).toIso8601String()},
            {'to_status': 'on_the_way', 'actor_kind': 'garage', 'created_at': DateTime.now().toUtc().subtract(const Duration(minutes: 1)).toIso8601String()},
          ],
        ),
      );
      expect(find.text('Partner is on the way'), findsOneWidget);
      expect(find.textContaining('9 min'), findsOneWidget);
      for (final s in ['Request Confirmed', 'Partner Assigned', 'On the Way', 'Arriving at Your Location', 'Assistance in Progress']) {
        expect(find.text(s), findsOneWidget, reason: s);
      }
    });
  });

  group('Station page', () {
    Map<String, Object?> rich() => {
          ...stationJson(),
          'name': 'Bhavya Charging Station',
          'operator_name': 'Bhavya',
          'amenities': ['restroom', 'wifi', 'cafe', 'waiting_lounge'],
          'accepted_payment_methods': ['cash', 'upi', 'debit_card'],
          'parking_spaces': 20,
          'max_power_kw': 220,
        };

    Future<MockRepo> open(WidgetTester t, {StationReviews? reviews, Locale locale = const Locale('en')}) async {
      usePhone(t);
      final repo = mockRepo();
      final n = DateTime.now().toUtc().add(const Duration(hours: 1));
      final from = DateTime.utc(n.year, n.month, n.day, n.hour, n.minute < 30 ? 30 : 0).add(Duration(hours: n.minute < 30 ? 0 : 1));
      when(() => repo.station('st1', lat: any(named: 'lat'), lng: any(named: 'lng'))).thenAnswer((_) async => StationDetail.fromJson(rich()));
      when(() => repo.slots('st1', any())).thenAnswer((_) async => SlotGrid.fromJson(gridJson(from, ['available', 'available', 'booked', 'available'])));
      when(() => repo.stationReviews('st1')).thenAnswer((_) async => reviews ?? const StationReviews());
      final router = GoRouter(initialLocation: '/s', routes: [
        GoRoute(path: '/s', builder: (_, _) => const SlotsScreen(stationId: 'st1')),
        GoRoute(path: '/book/details', builder: (_, _) => const Text('details page')),
      ]);
      await t.pumpWidget(harness(store: store, locale: locale, overrides: [retailRepositoryProvider.overrideWithValue(repo)], router: router));
      await settle(t);
      return repo;
    }

    testWidgets('header, info strip, connector and duration, dates, slots and info cards at 360 dp', (t) async {
      await open(t);
      expect(find.text('ChargeKaro Partner'), findsOneWidget);
      expect(find.text('Operated by Bhavya'), findsOneWidget);
      // No ratings yet: no rating pill, no ratings card (never made up).
      expect(find.byKey(const ValueKey('station-rating')), findsNothing);
      for (final s in ['Up to 220 kW', 'Open 24 Hours', '20 Parking', 'DC fast', 'Connector', 'Duration', 'Select Date', 'Available Slots']) {
        expect(find.text(s), findsWidgets, reason: s);
      }
      expect(find.text('Today'), findsOneWidget);
      expect(find.textContaining(RegExp(r'^\d+ slots$')), findsWidgets);
      final book = t.widget<FilledButton>(find.byKey(const ValueKey('book-slot')));
      expect(book.onPressed, isNull);
      expect(find.text('Pick a time to book'), findsOneWidget);
      await t.scrollUntilVisible(find.byKey(const ValueKey('card-payment')), 200, scrollable: find.byType(Scrollable).first);
      expect(find.text('Cash, UPI, Debit card'), findsOneWidget);
      expect(find.text('Facilities'), findsWidgets);
      expect(find.byKey(const ValueKey('card-ratings')), findsNothing);
      expect(find.byKey(const ValueKey('card-cost')), findsNothing, reason: 'no published tariff in this station');
    });

    testWidgets('real ratings show in the header and as a card', (t) async {
      await open(t, reviews: StationReviews.fromJson({'average': 4.7, 'count': 328, 'stars': {'5': 300}, 'recent': []}));
      expect(find.text('4.7 (328)'), findsWidgets);
      await t.scrollUntilVisible(find.byKey(const ValueKey('card-ratings')), 200, scrollable: find.byType(Scrollable).first);
      expect(find.text('View reviews'), findsOneWidget);
    });

    testWidgets('picking a time fills the Book Slot button', (t) async {
      await open(t);
      await tapVisible(t, find.bySemanticsLabel(RegExp(r', Available$')).first);
      await t.pump();
      expect(find.textContaining('Book Slot ('), findsOneWidget);
      expect(find.text('Next: your name and phone, then payment'), findsOneWidget);
    });

    testWidgets('Telugu at 360 dp: no overflow', (t) async {
      await open(t, locale: const Locale('te'));
      expect(find.text('ChargeKaro పార్ట్‌నర్'), findsOneWidget);
    });
  });

  testWidgets('result card: facilities (max 3, then +N) and power, no status or connector chips', (t) async {
    usePhone(t);
    final s = StationSummary.fromJson({
      ...stationJson(),
      'amenities': ['restroom', 'wifi', 'cafe', 'atm'],
      'parking_spaces': 10,
      'is_demo': true,
    });
    await t.pumpWidget(harness(store: store, overrides: const [], child: Scaffold(body: ListView(children: [StationCard(station: s, onOpen: () {})]))));
    await settle(t);
    expect(find.text('Parking'), findsOneWidget);
    expect(find.text('Restroom'), findsOneWidget);
    expect(find.text('Wi-Fi'), findsOneWidget);
    expect(find.text('+2'), findsOneWidget);
    expect(find.text('Up to 60 kW'), findsOneWidget);
    for (final gone in ['Demo', 'CCS2', 'Available', 'On route']) {
      expect(find.text(gone), findsNothing, reason: gone);
    }
  });

  testWidgets('connector, distance and sort pills and the filter button fit on one row at 360 dp', (t) async {
    usePhone(t);
    final repo = mockRepo();
    when(() => repo.searchStations(any(), any(), any())).thenAnswer((_) async => SearchResult.fromJson({
          'in_service_area': true,
          'radius_km': 5,
          'stations': [stationJson()],
        }));
    when(() => repo.drivingDistances(any(), any(), any())).thenAnswer((_) async => const <String, DrivingDistance>{});
    await store.setConnectorChoice('type2_ac');
    await t.pumpWidget(harness(store: store, overrides: [
      retailRepositoryProvider.overrideWithValue(repo),
      locationServiceProvider.overrideWithValue(FakeLocation(LocationFound(17.45, 78.39, accuracyMeters: 20, timestamp: DateTime.now()))),
    ], child: const ExploreScreen()));
    await settle(t);
    await t.tap(find.byIcon(Icons.my_location_rounded).first);
    await settle(t);
    final width = t.view.physicalSize.width / t.view.devicePixelRatio;
    for (final k in ['connector-pill', 'radius-pill', 'sort-pill', 'filters-pill']) {
      final r = t.getRect(find.byKey(ValueKey(k)));
      expect(r.left >= 0 && r.right <= width, isTrue, reason: '$k at $r');
    }
    expect(find.text('Route'), findsWidgets);
    expect(find.text('5 km'), findsOneWidget);
    expect(find.text('Nearest'), findsOneWidget);
  });
}
