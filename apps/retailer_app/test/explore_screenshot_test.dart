// Renders the Explore screen to docs/screens/*.png with the real fonts,
// icons and pictures, to compare with the design mockup. Only runs when
// SCREENSHOTS=1 is set:
//   SCREENSHOTS=1 flutter test test/explore_screenshot_test.dart --update-goldens
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:retailer_app/data/local_store.dart';
import 'package:retailer_app/data/models.dart';
import 'package:retailer_app/state/providers.dart';
import 'package:retailer_app/ui/explore/explore_screen.dart';

import 'support.dart';

final _on = Platform.environment['SCREENSHOTS'] == '1';

Future<void> _loadFonts() async {
  // The theme asks for packages/shared_ui/PlusJakartaSans; register both names.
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

void main() {
  setUpAll(() async {
    registerFallbackValue(const TripPlace(label: 'x', latitude: 0, longitude: 0));
    registerFallbackValue(RoutePlan.fromJson({'distance_km': 1, 'duration_minutes': 1, 'path': []}));
    registerFallbackValue(<StationSummary>[]);
    registerFallbackValue(DateTime.utc(2000));
    if (_on) await _loadFonts();
  });

  Future<void> shoot(WidgetTester t, String name, {double width = 360, Brightness platform = Brightness.light}) async {
    t.view.physicalSize = Size(width * 3, 2340);
    t.view.devicePixelRatio = 3;
    t.platformDispatcher.platformBrightnessTestValue = platform;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearPlatformBrightnessTestValue);
    final store = await LocalStore.memory();
    await store.setConnectorChoice(null);
    await store.saveSearch(SavedSearch(
      label: 'Vijayawada',
      latitude: 17.38,
      longitude: 78.48,
      radiusKm: 5,
      fromDevice: false,
      from: const TripPlace(label: 'Hyderabad', latitude: 17.38, longitude: 78.48),
      to: const TripPlace(label: 'Vijayawada', latitude: 16.51, longitude: 80.65),
    ));
    final repo = mockRepo();
    final plan = RoutePlan.fromJson({
      'distance_km': 269,
      'duration_minutes': 211,
      'path': [
        [17.38, 78.48],
        [16.51, 80.65],
      ],
    });
    final next = DateTime.now().toUtc().add(const Duration(minutes: 15)).toIso8601String();
    when(() => repo.planRoutes(any(), any())).thenAnswer((_) async => [plan]);
    when(() => repo.searchAlongRoute(any(), any())).thenAnswer((_) async => SearchResult.fromJson({
          'in_service_area': true,
          'corridor_km': 5,
          'generated_at': DateTime.now().toUtc().toIso8601String(),
          'stations': [
            for (final (i, n) in ['Green Volt – LB Nagar', 'Chouttupal Highway Charge', 'Suryapet EV Point', 'Vijayawada Fast Charge'].indexed)
              {
                ...stationJson(id: 'st$i'),
                'name': n,
                'address_line1': 'Vijayawada Highway, LB Nagar',
                'distance_km': null,
                'off_route_km': 0.2,
                'along_route_km': 9.0 + i * 60,
                'connector_types': ['ccs2', 'type2_ac'],
                'points': {'total': 2, 'available': 2, 'in_use': 0, 'unavailable': 0},
                'next_available': {'start_at': next, 'charging_point_id': 'p1', 'charging_point_code': 'A1'},
              },
          ],
        }));
    final router = GoRouter(routes: [GoRoute(path: '/', builder: (_, _) => const ExploreScreen())]);
    await t.pumpWidget(harness(store: store, router: router, overrides: [retailRepositoryProvider.overrideWithValue(repo)]));
    // Real pictures need real async decoding.
    await t.runAsync(() async {
      final ctx = t.element(find.byType(ExploreScreen));
      for (final a in ['assets/images/explore_hero.png', 'assets/images/station_1.png', 'assets/images/station_2.png', 'assets/images/station_3.png']) {
        await precacheImage(AssetImage(a), ctx);
      }
    });
    await settle(t);
    await t.tap(find.text('Route').first);
    await settle(t);
    await expectLater(find.byType(ExploreScreen), matchesGoldenFile('../../../docs/screens/$name.png'));
  }

  testWidgets('explore v2 at 360 dp', (t) => shoot(t, 'explore_v2'), skip: !_on);
  testWidgets('explore v2 at 411 dp', (t) => shoot(t, 'explore_v2_411', width: 411), skip: !_on);
  testWidgets('explore v2, phone in dark mode', (t) => shoot(t, 'explore_v2_dark_phone', platform: Brightness.dark), skip: !_on);
}
