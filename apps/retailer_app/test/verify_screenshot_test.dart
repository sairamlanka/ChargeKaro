// Renders the after-payment "Secure your account" sheet and the optional
// "Verify now" on the details step to docs/screens/. Only with SCREENSHOTS=1:
//   SCREENSHOTS=1 flutter test test/verify_screenshot_test.dart --update-goldens
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:retailer_app/data/local_store.dart';
import 'package:retailer_app/data/models.dart';
import 'package:retailer_app/state/providers.dart';
import 'package:retailer_app/ui/booking/confirmation_screen.dart';
import 'package:retailer_app/ui/booking/details_screen.dart';

import 'registration_email_test.dart' show draftJson;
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
    final r = mockRepo(userId: 'u1');
    when(() => r.sessionPhone).thenReturn('+919876543210');
    when(() => r.sessionPhoneVerified).thenReturn(false);
    when(() => r.whatsappOtp).thenReturn(false);
    when(() => r.profile()).thenAnswer((_) async => CustomerProfile.fromJson({'id': 'u1', 'email': 'ravi@example.com'}));
    when(() => r.booking(any())).thenAnswer((_) async => CustomerBooking.fromJson(bookingJson()));
    when(() => r.terms()).thenAnswer((_) async => BookingTerms.fromJson(termsJson));
    return r;
  }

  Future<void> shoot(WidgetTester t, String name, Widget child) async {
    t.view.physicalSize = const Size(360 * 3, 2340);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final store = await LocalStore.memory();
    await store.saveDraft(draftJson());
    await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo())], child: child));
    await settle(t);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('../../../docs/screens/$name.png'));
  }

  testWidgets('secure account sheet', (t) => shoot(t, 'verify_after_payment', const ConfirmationScreen(bookingId: 'b1')), skip: !_on);
  testWidgets('details verify link', (t) => shoot(t, 'verify_on_details', const DetailsScreen()), skip: !_on);
}
