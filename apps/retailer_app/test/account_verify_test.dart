import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:retailer_app/data/local_store.dart';
import 'package:retailer_app/data/models.dart';
import 'package:retailer_app/state/providers.dart';
import 'package:retailer_app/ui/booking/confirmation_screen.dart';
import 'package:retailer_app/ui/booking/details_screen.dart';

import 'registration_email_test.dart' show draftJson;

import 'support.dart';

void main() {
  setUpAll(() => registerFallbackValue(DateTime.utc(2000)));

  late LocalStore store;
  setUp(() async => store = await LocalStore.memory());

  /// Signed in with email; [phone] saved but not verified unless [phoneVerified].
  MockRepo repoFor({String? phone = '+919876543210', bool phoneVerified = false, bool emailVerified = true, bool phoneChannels = true}) {
    final repo = mockRepo(userId: 'u1');
    when(() => repo.sessionPhone).thenReturn(phone);
    when(() => repo.sessionPhoneVerified).thenReturn(phoneVerified);
    when(() => repo.canVerifyPhone).thenReturn(phoneChannels);
    when(() => repo.emailSignIn).thenReturn(!phoneChannels);
    when(() => repo.profile()).thenAnswer((_) async => CustomerProfile.fromJson({
          'id': 'u1',
          'email': 'ravi@example.com',
          if (emailVerified) 'email_verified_at': '2026-11-16T10:00:00Z',
        }));
    when(() => repo.booking(any())).thenAnswer((inv) async => CustomerBooking.fromJson(bookingJson(id: inv.positionalArguments.first as String)));
    when(() => repo.changePhone(any())).thenAnswer((_) async {});
    when(() => repo.whatsappOtp).thenReturn(false);
    return repo;
  }

  Future<void> confirm(WidgetTester t, MockRepo repo, {String id = 'b1'}) async {
    usePhone(t);
    await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)], child: ConfirmationScreen(bookingId: id)));
    await settle(t);
  }

  testWidgets('after paying: an unverified mobile is offered for verification (verify and link)', (t) async {
    final repo = repoFor();
    await confirm(t, repo);
    expect(find.text('Secure your account'), findsOneWidget);
    expect(find.text('Verify your mobile number to get booking updates by SMS or WhatsApp.'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('secure-verify')));
    await settle(t);
    // The code sheet for this number, as a link to this account (not a sign-in).
    expect(find.text('Verify your mobile number'), findsOneWidget);
    verify(() => repo.changePhone('+919876543210')).called(1);
    verifyNever(() => repo.sendOtp(any(), whatsappOptIn: any(named: 'whatsappOptIn')));
  });

  testWidgets('"Later": not again for the same booking; stops after three', (t) async {
    final repo = repoFor();
    for (final id in ['b1', 'b2', 'b3']) {
      await confirm(t, repo, id: id);
      expect(find.text('Secure your account'), findsOneWidget, reason: id);
      await t.tap(find.byKey(const ValueKey('secure-later')));
      await settle(t);
      await t.pumpWidget(const SizedBox());
      await confirm(t, repo, id: id);
      expect(find.text('Secure your account'), findsNothing, reason: 'once per booking ($id)');
      await t.pumpWidget(const SizedBox());
    }
    expect(store.verifyPromptDismissals(), 3);
    await confirm(t, repo, id: 'b4');
    expect(find.text('Secure your account'), findsNothing, reason: 'stopped after 3 x Later');
  });

  testWidgets('email-only mode: no phone verification offered; an unverified email is', (t) async {
    await confirm(t, repoFor(phoneChannels: false));
    expect(find.text('Secure your account'), findsNothing, reason: 'mobile cannot be verified without SMS/WhatsApp');
    await t.pumpWidget(const SizedBox());
    await confirm(t, repoFor(phoneChannels: false, emailVerified: false), id: 'b2');
    expect(find.text('Secure your account'), findsOneWidget);
    expect(find.text('Verify your email to get receipts and booking updates.'), findsOneWidget);
  });

  testWidgets('nothing to verify: no prompt', (t) async {
    await confirm(t, repoFor(phoneVerified: true));
    expect(find.text('Secure your account'), findsNothing);
  });

  group('booking details step', () {
    Future<void> details(WidgetTester t, MockRepo repo) async {
      usePhone(t);
      await store.saveDraft(draftJson());
      when(() => repo.terms()).thenAnswer((_) async => BookingTerms.fromJson(termsJson));
      await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)], child: const DetailsScreen()));
      await settle(t);
    }

    testWidgets('an unverified number offers an optional "Verify now"; paying is not blocked', (t) async {
      final repo = repoFor();
      await details(t, repo);
      expect(find.byKey(const ValueKey('verify-phone-now')), findsOneWidget);
      expect(find.text('Verify now (optional)'), findsOneWidget);
      // Straight on to payment, not to a sign-in code.
      expect(find.text('Continue'), findsOneWidget);
      expect(find.text('Continue to verify'), findsNothing);
    });

    testWidgets('email-only mode: no phone verify option', (t) async {
      await details(t, repoFor(phoneChannels: false));
      expect(find.byKey(const ValueKey('verify-phone-now')), findsNothing);
    });

    testWidgets('a verified number shows no link', (t) async {
      await details(t, repoFor(phoneVerified: true));
      expect(find.byKey(const ValueKey('verify-phone-now')), findsNothing);
    });
  });
}
