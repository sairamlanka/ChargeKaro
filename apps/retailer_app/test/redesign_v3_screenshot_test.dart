// Renders Near Me, the Map tab and the Roadside Assistance screens to
// docs/screens/*.png with the real fonts, icons and pictures, to compare
// with the mockups. Only runs when SCREENSHOTS=1 is set:
//   SCREENSHOTS=1 flutter test test/redesign_v3_screenshot_test.dart --update-goldens
// Map tiles come from the network, so the map background is blank here.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
import 'package:retailer_app/ui/explore/explore_screen.dart';
import 'package:retailer_app/ui/station/connector_pick_screen.dart';
import 'package:retailer_app/ui/station/slots_screen.dart';
import 'package:retailer_app/ui/station/walk_in_screen.dart';
import 'package:retailer_app/ui/bookings/bookings_screen.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';

import 'support.dart';

final _on = Platform.environment['SCREENSHOTS'] == '1';

class _MockAssist extends Mock implements AssistanceRepository {}

Future<void> _loadFonts() async {
  for (final family in ['packages/shared_ui/PlusJakartaSans', 'PlusJakartaSans']) {
    final loader = FontLoader(family);
    for (final w in [400, 500, 600, 700, 800]) {
      final f = File('../../packages/shared_ui/fonts/PlusJakartaSans-$w.ttf');
      if (f.existsSync()) loader.addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
    }
    await loader.load();
  }
  final root = Platform.environment['FLUTTER_ROOT'] ?? '';
  final icons = File('$root/bin/cache/artifacts/material_fonts/materialicons-regular.otf');
  if (icons.existsSync()) {
    final loader = FontLoader('MaterialIcons')..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())));
    await loader.load();
  }
}

Map<String, Object?> _req(String status, {int? eta, bool live = false, String type = 'battery_issue', String id = 'req1'}) => {
      'id': id,
      'reference': 'RSA-2611-0042',
      'status': status,
      'breakdown_type': type,
      'latitude': 17.4483,
      'longitude': 78.3915,
      'address_text': 'Madhapur, Hyderabad',
      'search_radius_km': 5,
      'round': 1,
      'seconds_left': 45,
      'round_expires_at': DateTime.now().toUtc().add(const Duration(seconds: 45)).toIso8601String(),
      'garages_notified': 4,
      'garages_pending': 4,
      'created_at': DateTime.now().toUtc().subtract(const Duration(days: 3)).toIso8601String(),
      'accepted_at': status == 'searching' ? null : DateTime.now().toUtc().subtract(const Duration(minutes: 6)).toIso8601String(),
      if (status != 'searching')
        'garage': {
          'id': 'g1',
          'name': 'Volt Rescue Garage',
          'contact_phone': '+919876543210',
          'address': 'Kondapur',
          'latitude': 17.4600,
          'longitude': 78.3600,
          'avg_rating': null,
          'rating_count': 0,
        },
      'eta_minutes': eta,
      if (live) 'garage_location': {'latitude': 17.455, 'longitude': 78.375, 'updated_at': DateTime.now().toUtc().toIso8601String()},
      'events': [
        if (status != 'searching')
          {'to_status': 'accepted', 'actor_kind': 'garage', 'created_at': DateTime.now().toUtc().subtract(const Duration(minutes: 6)).toIso8601String()},
        if (live) {'to_status': 'on_the_way', 'actor_kind': 'garage', 'created_at': DateTime.now().toUtc().subtract(const Duration(minutes: 4)).toIso8601String()},
      ],
    };

void main() {
  setUpAll(() async {
    registerFallbackValue(DateTime.utc(2000));
    // Map tile cache folder (no plugins in tests).
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => Directory.systemTemp.path,
    );
    if (_on) await _loadFonts();
  });

  Future<void> shoot(WidgetTester t, String name, {required String start, Future<void> Function(WidgetTester)? then, Locale locale = const Locale('en'), bool dark = false, bool rich = false, Finder? target}) async {
    t.view.physicalSize = const Size(360 * 3, 2340);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final store = await LocalStore.memory();
    await store.setConnectorChoice(null);
    final repo = mockRepo(userId: 'u1', phone: '+919999999999');
    when(() => repo.profile()).thenAnswer((_) async => null);
    when(() => repo.areaName(any(), any())).thenAnswer((_) async => 'Madhapur, Hyderabad');
    final next = DateTime.now().toUtc().add(const Duration(minutes: 25)).toIso8601String();
    when(() => repo.searchStations(any(), any(), any())).thenAnswer((_) async => SearchResult.fromJson({
          'in_service_area': true,
          'radius_km': 5,
          'stations': [
            for (final (i, n) in ['Green Volt – Madhapur Metro Fast Charging Hub', 'Kondapur EV Point', 'Hitech City Charge Plaza'].indexed)
              {
                ...stationJson(id: 'st$i'),
                'name': n,
                'address_line1': 'Road No. 36, Jubilee Hills',
                'distance_km': 0.8 + i * 1.3,
                'connector_types': ['ccs2', 'type2_ac'],
                'amenities': [['restroom', 'cafe', 'wifi', 'atm'], ['restroom'], <String>[]][i],
                'parking_spaces': [12, 0, 6][i],
                'points': {'total': 2, 'available': 2 - (i % 2), 'in_use': i % 2, 'unavailable': 0, 'status_updated_at': DateTime.now().toUtc().subtract(Duration(days: 12 * i, minutes: 5)).toIso8601String()},
                'next_available': {'start_at': next, 'charging_point_id': 'p1', 'charging_point_code': 'A1'},
              },
          ],
        }));
    when(() => repo.drivingDistances(any(), any(), any())).thenAnswer((_) async => {
          'st0': const DrivingDistance(distanceKm: 1.4, durationMinutes: 6),
          'st1': const DrivingDistance(distanceKm: 3.9, durationMinutes: 11),
        });
    when(() => repo.mapStations()).thenAnswer((_) async => const [
          MapStation(id: 'a', name: 'Green Volt', latitude: 17.44, longitude: 78.39, city: 'Hyderabad'),
          MapStation(id: 'b', name: 'Kondapur EV', latitude: 17.46, longitude: 78.36, city: 'Hyderabad'),
          MapStation(id: 'c', name: 'Vijayawada Fast', latitude: 16.51, longitude: 80.65, city: 'Vijayawada'),
          MapStation(id: 'd', name: 'Bengaluru Hub', latitude: 12.97, longitude: 77.59, city: 'Bengaluru'),
          MapStation(id: 'e', name: 'Chennai Point', latitude: 13.08, longitude: 80.27, city: 'Chennai'),
        ]);
    final from = DateTime.now().toUtc().add(const Duration(hours: 1));
    final slotStart = DateTime.utc(from.year, from.month, from.day, from.hour);
    when(() => repo.station(any(), lat: any(named: 'lat'), lng: any(named: 'lng'))).thenAnswer((_) async => StationDetail.fromJson({
          ...stationJson(),
          'name': 'Bhavya Charging Station',
          'operator_name': 'Bhavya',
          'address_line1': 'Hafeezpet',
          'amenities': ['restroom', 'wifi', 'cafe', 'waiting_lounge'],
          'accepted_payment_methods': ['cash', 'upi', 'debit_card'],
          'parking_spaces': 20,
          'max_power_kw': 220,
          'points_detail': [
            {
              ...((stationJson()['points_detail'] as List).first as Map<String, Object?>),
              'price_per_kwh_paise': 1000,
              if (rich) 'status_updated_at': DateTime.now().toUtc().subtract(const Duration(hours: 6)).toIso8601String(),
            },
            if (rich)
              {
                'id': 'p2',
                'code': 'B1',
                'current_type': 'ac',
                'max_power_kw': 7.4,
                'operational_status': 'available',
                'bookable': true,
                'max_booking_minutes': 120,
                'status_updated_at': DateTime.now().toUtc().subtract(const Duration(hours: 6)).toIso8601String(),
                'connectors': [
                  {'number': 1, 'type': 'type2_ac', 'max_power_kw': 7.4},
                ],
              },
          ],
          if (rich) 'description': 'Fast and reliable EV charging on the highway, with a waiting area and food court nearby.',
          if (rich) 'is_24x7': true,
        }));
    when(() => repo.slots(any(), any())).thenAnswer((_) async => SlotGrid.fromJson(
        gridJson(slotStart, ['available', 'available', 'booked', 'available', 'available', 'blocked', 'available', 'available', 'available', 'available', 'available', 'available'])));
    when(() => repo.stationReviews(any())).thenAnswer((_) async => StationReviews.fromJson({
          'average': 4.7,
          'count': 328,
          'stars': {'5': 250, '4': 60, '3': 18},
          'recent': [
            if (rich) ...[
              {'rating': 5, 'name': 'Ravi Kumar', 'comment': 'Charging was quick and the staff helped me plug in.', 'created_at': DateTime.now().toUtc().subtract(const Duration(days: 2)).toIso8601String()},
              {'rating': 4, 'name': 'Sneha', 'comment': 'Clean restroom and good waiting area.', 'created_at': DateTime.now().toUtc().subtract(const Duration(days: 5)).toIso8601String()},
            ],
          ],
        }));
    when(() => repo.myBookings()).thenAnswer((_) async => const []);
    when(() => repo.myWaitlist()).thenAnswer((_) async => const []);
    final assist = _MockAssist();
    when(() => assist.myRequest()).thenAnswer((_) async => null);
    when(() => assist.requestChanges(any())).thenAnswer((_) => const Stream<void>.empty());
    when(() => assist.myRequests()).thenAnswer((_) async => [
          AssistanceRequest.fromJson({..._req('completed', type: 'mechanical_issue'), 'id': 'h1'}),
          AssistanceRequest.fromJson({..._req('cancelled_by_customer', type: 'towing'), 'id': 'h2'}),
          AssistanceRequest.fromJson({..._req('on_the_way', type: 'battery_issue'), 'id': 'h3'}),
        ]);
    for (final (id, json) in [
      ('searching', _req('searching')),
      ('assigned', _req('accepted', eta: 12)),
      ('live', _req('on_the_way', eta: 9, live: true)),
    ]) {
      when(() => assist.myRequest(id)).thenAnswer((_) async => AssistanceRequest.fromJson({...json, 'id': id}));
    }
    final router = GoRouter(initialLocation: start, routes: [
      GoRoute(path: '/', builder: (_, _) => const ExploreScreen()),
      GoRoute(path: '/assist', builder: (_, _) => const AssistHomeScreen()),
      GoRoute(path: '/assist/request', builder: (_, _) => const AssistRequestScreen()),
      GoRoute(path: '/assist/r/:id', builder: (_, s) => AssistTrackScreen(requestId: s.pathParameters['id']!)),
      GoRoute(path: '/station/:id', builder: (_, s) => SlotsScreen(stationId: s.pathParameters['id']!, initialConnector: s.uri.queryParameters['connector'])),
      GoRoute(
        path: '/station/:id/connectors',
        builder: (_, s) => ConnectorPickScreen(stationId: s.pathParameters['id']!, walkIn: s.uri.queryParameters['mode'] == 'walkin'),
      ),
      GoRoute(path: '/station/:id/walk-in', builder: (_, s) => WalkInScreen(stationId: s.pathParameters['id']!, connector: s.uri.queryParameters['connector'])),
      GoRoute(path: '/bookings', builder: (_, _) => const BookingsScreen()),
    ]);
    await t.pumpWidget(harness(store: store, router: router, locale: locale, themeMode: dark ? ThemeMode.dark : ThemeMode.light, overrides: [
      retailRepositoryProvider.overrideWithValue(repo),
      assistanceRepositoryProvider.overrideWithValue(assist),
      locationServiceProvider.overrideWithValue(FakeLocation(LocationFound(17.4483, 78.3915, accuracyMeters: 20, timestamp: DateTime.now()))),
    ]));
    await t.runAsync(() async {
      final ctx = t.element(find.byType(Navigator).first);
      for (final a in ['assets/images/near_me_hero.png', 'assets/images/assist_hero.png', 'assets/images/station_1.png', 'assets/images/station_2.png', 'assets/images/station_3.png', 'assets/images/walk_in_car.png']) {
        await precacheImage(AssetImage(a), ctx);
      }
    });
    await settle(t);
    if (then != null) await then(t);
    await expectLater(target ?? find.byType(MaterialApp), matchesGoldenFile('../../../docs/screens/$name.png'));
  }

  Future<void> nearMe(WidgetTester t) async {
    await t.tap(find.byIcon(Icons.my_location_rounded).first);
    await settle(t);
  }

  testWidgets('near me v3', (t) => shoot(t, 'near_me_v3', start: '/', then: nearMe), skip: !_on);
  testWidgets('near me v3 scrolled', (t) => shoot(t, 'near_me_v3_list', start: '/', then: (t) async {
        await nearMe(t);
        await t.drag(find.byType(Scrollable).first, const Offset(0, -520));
        await settle(t);
      }), skip: !_on);
  testWidgets('walk-in card', (t) => shoot(t, 'walkin_1_card', start: '/', then: (t) async {
        await nearMe(t);
        await t.drag(find.byType(Scrollable).first, const Offset(0, -420));
        await settle(t);
      }), skip: !_on);
  testWidgets('advance card', (t) => shoot(t, 'walkin_2_advance_card', start: '/', then: (t) async {
        await nearMe(t);
        await t.tap(find.byKey(const ValueKey('advance-toggle')));
        await settle(t);
        await t.drag(find.byType(Scrollable).first, const Offset(0, -420));
        await settle(t);
      }), skip: !_on);
  testWidgets('mode switching screen', (t) async {
    await shoot(t, 'walkin_9_switching', start: '/', target: find.byType(Overlay).first, then: (t) async {
      await nearMe(t);
      await t.tap(find.byKey(const ValueKey('advance-toggle')));
      for (var i = 0; i < 5; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
    });
    await t.pump(const Duration(seconds: 2));
  }, skip: !_on);
  testWidgets('walk-in connectors', (t) => shoot(t, 'walkin_3_connectors', start: '/station/st0/connectors?mode=walkin', rich: true), skip: !_on);
  testWidgets('walk-in connectors dark', (t) => shoot(t, 'walkin_3_connectors_dark', start: '/station/st0/connectors?mode=walkin', rich: true, dark: true), skip: !_on);
  Future<void> tab(WidgetTester t, String name) async {
    await t.tap(find.text(name));
    await settle(t);
  }

  testWidgets('station details dark', (t) => shoot(t, 'walkin_7_details_dark', start: '/station/st0/connectors?mode=walkin', rich: true, dark: true, then: (t) => tab(t, 'Details')), skip: !_on);
  testWidgets('station details', (t) => shoot(t, 'walkin_7_details', start: '/station/st0/connectors?mode=walkin', rich: true, then: (t) => tab(t, 'Details')), skip: !_on);
  testWidgets('station reviews dark', (t) => shoot(t, 'walkin_8_reviews_dark', start: '/station/st0/connectors?mode=walkin', rich: true, dark: true, then: (t) => tab(t, 'Reviews')), skip: !_on);
  testWidgets('walk-in time dark', (t) => shoot(t, 'walkin_5_time_dark', start: '/station/st0/walk-in?connector=ccs2', rich: true, dark: true), skip: !_on);
  testWidgets('walk-in units', (t) => shoot(t, 'walkin_4_units', start: '/station/st0/walk-in?connector=ccs2', then: (t) async {
        await t.tap(find.text('Units'));
        await settle(t);
        await t.enterText(find.byKey(const ValueKey('walkin-units')), '20');
        await settle(t);
        FocusManager.instance.primaryFocus?.unfocus();
        await settle(t);
      }), skip: !_on);
  testWidgets('walk-in time', (t) => shoot(t, 'walkin_5_time', start: '/station/st0/walk-in?connector=ccs2'), skip: !_on);
  testWidgets('advance connectors', (t) => shoot(t, 'walkin_6_advance_connectors', start: '/station/st0/connectors?mode=advance', rich: true), skip: !_on);
  testWidgets('map v1', (t) => shoot(t, 'map_v1', start: '/', then: (t) async {
        await t.tap(find.text('Map').first);
        await settle(t);
      }), skip: !_on);
  testWidgets('assistance home', (t) => shoot(t, 'assistance_home', start: '/assist'), skip: !_on);
  testWidgets('assistance home telugu', (t) => shoot(t, 'assistance_home_te', start: '/assist', locale: const Locale('te')), skip: !_on);
  testWidgets('assistance details', (t) => shoot(t, 'assistance_flow_1_details', start: '/assist', then: (t) async {
        await t.tap(find.byKey(const ValueKey('assist-now')));
        await settle(t);
        await t.tap(find.byKey(const ValueKey('assist-type-battery_issue')));
        await settle(t);
      }), skip: !_on);
  testWidgets('assistance searching', (t) => shoot(t, 'assistance_flow_2_searching', start: '/assist/r/searching'), skip: !_on);
  testWidgets('assistance assigned', (t) => shoot(t, 'assistance_flow_3_assigned', start: '/assist/r/assigned'), skip: !_on);
  testWidgets('station page', (t) => shoot(t, 'station_page_v1', start: '/station/st0'), skip: !_on);
  testWidgets('station page with a time picked', (t) => shoot(t, 'station_page_v1_picked', start: '/station/st0', then: (t) async {
        await t.drag(find.byType(Scrollable).first, const Offset(0, -420));
        await settle(t);
        await t.tap(find.bySemanticsLabel(RegExp(r', Available$')).at(1));
        await settle(t);
      }), skip: !_on);
  testWidgets('station page lower', (t) => shoot(t, 'station_page_v1_lower', start: '/station/st0', then: (t) async {
        await t.drag(find.byType(Scrollable).first, const Offset(0, -900));
        await settle(t);
      }), skip: !_on);
  testWidgets('bookings tabs', (t) => shoot(t, 'bookings_tabs', start: '/bookings'), skip: !_on);
  testWidgets('assistance live', (t) => shoot(t, 'assistance_flow_4_in_progress', start: '/assist/r/live'), skip: !_on);
}
