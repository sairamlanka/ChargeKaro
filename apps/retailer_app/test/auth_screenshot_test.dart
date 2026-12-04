// Renders Sign in, Create account and Verify your email to docs/screens/.
// Only with SCREENSHOTS=1:
//   SCREENSHOTS=1 flutter test test/auth_screenshot_test.dart --update-goldens
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:retailer_app/data/local_store.dart';
import 'package:retailer_app/state/providers.dart';
import 'package:retailer_app/ui/auth/auth_screen.dart';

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

  MockRepo repo() {
    final r = mockRepo();
    when(() => r.googleSignIn).thenReturn(true);
    when(() => r.emailSignIn).thenReturn(true);
    when(() => r.sendEmailSignInCode(any())).thenAnswer((_) async {});
    return r;
  }

  Future<void> shoot(WidgetTester t, String name, Future<void> Function() steps) async {
    t.view.physicalSize = const Size(360 * 3, 2340);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final store = await LocalStore.memory();
    await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo())],
        child: AuthScreen(onSkip: () {}, onSignedIn: () async {})));
    await settle(t);
    await steps();
    await settle(t, const Duration(milliseconds: 100), 40);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('../../../docs/screens/$name.png'));
  }

  testWidgets('sign in', (t) => shoot(t, 'auth_sign_in', () async {
        await t.enterText(find.byKey(const ValueKey('auth-mobile')), '98765 43210');
        FocusManager.instance.primaryFocus?.unfocus();
      }), skip: !_on);

  testWidgets('create account', (t) => shoot(t, 'auth_create_account', () async {
        await t.tap(find.byKey(const ValueKey('auth-create-account')));
        await settle(t);
        await t.tap(find.byKey(const ValueKey('auth-whatsapp')));
      }), skip: !_on);

  testWidgets('verify email', (t) => shoot(t, 'auth_verify_email', () async {
        await t.enterText(find.byKey(const ValueKey('auth-mobile')), '9876543210');
        await t.enterText(find.byKey(const ValueKey('signin-email')), 'sairam@example.com');
        await t.tap(find.byKey(const ValueKey('auth-send-code')));
        await settle(t);
      }), skip: !_on);
}
