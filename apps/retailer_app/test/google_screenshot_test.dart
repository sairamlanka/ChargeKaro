// Renders the sign-in screen with "Continue with Google" and the
// "Add your mobile number" popup to docs/screens/. Only with SCREENSHOTS=1:
//   SCREENSHOTS=1 flutter test test/google_screenshot_test.dart --update-goldens
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:retailer_app/data/local_store.dart';
import 'package:retailer_app/state/providers.dart';
import 'package:retailer_app/ui/bookings/bookings_screen.dart';
import 'package:retailer_app/ui/booking/phone_verification.dart';

import 'support.dart';

final _on = Platform.environment['SCREENSHOTS'] == '1';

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

void main() {
  setUpAll(() async {
    registerFallbackValue(DateTime.utc(2000));
    if (_on) await _loadFonts();
  });

  Future<void> shoot(WidgetTester t, String name, Widget child, MockRepo repo) async {
    t.view.physicalSize = const Size(360 * 3, 2340);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final store = await LocalStore.memory();
    await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)], child: child));
    await settle(t);
    await t.runAsync(() async {
      for (final e in find.byType(Image).evaluate()) {
        await precacheImage((e.widget as Image).image, e);
      }
    });
    await settle(t);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('../../../docs/screens/$name.png'));
  }

  testWidgets('sign-in with Google', (t) async {
    final repo = mockRepo();
    when(() => repo.googleSignIn).thenReturn(true);
    when(() => repo.emailSignIn).thenReturn(true);
    await shoot(t, 'google_sign_in', const SignInScreen(), repo);
  }, skip: !_on);

  testWidgets('add mobile popup', (t) async {
    final repo = mockRepo(userId: 'u1');
    when(() => repo.canVerifyPhone).thenReturn(false);
    when(() => repo.emailSignIn).thenReturn(true);
    await shoot(
        t,
        'google_add_mobile',
        Scaffold(
          body: Consumer(builder: (context, ref, _) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (find.byKey(const ValueKey('add-mobile-sheet')).evaluate().isEmpty) showAddMobileSheet(context);
            });
            return const Center(child: Text('Slots'));
          }),
        ),
        repo);
  }, skip: !_on);
}
