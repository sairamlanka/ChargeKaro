import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:retailer_app/data/local_store.dart';
import 'package:retailer_app/data/models.dart';
import 'package:retailer_app/data/whatsapp_otp.dart';
import 'package:retailer_app/state/providers.dart';
import 'package:retailer_app/ui/booking/phone_verification.dart';
import 'package:retailer_app/ui/explore/explore_screen.dart';
import 'package:retailer_app/ui/profile/profile_screen.dart';

import 'support.dart';

void main() {
  late LocalStore store;
  setUp(() async => store = await LocalStore.memory());

  MockRepo repoWith({String? userId}) {
    final repo = mockRepo(userId: userId, phone: userId == null ? null : '+919876543210');
    when(() => repo.whatsappOtp).thenReturn(true);
    when(() => repo.sendOtp(any(), whatsappOptIn: any(named: 'whatsappOptIn')))
        .thenAnswer((i) async => i.namedArguments[#whatsappOptIn] == true ? const OtpSent(OtpChannel.whatsapp) : OtpSent.sms);
    when(() => repo.devOtpCode(any())).thenAnswer((_) async => null);
    when(() => repo.verifyOtp(any(), any())).thenAnswer((_) async {});
    when(() => repo.setWhatsAppOptIn(any())).thenAnswer((_) async {});
    return repo;
  }

  Widget page(MockRepo repo, Widget child, {CustomerProfile? profile}) => harness(store: store, overrides: [
        retailRepositoryProvider.overrideWithValue(repo),
        if (profile != null) profileProvider.overrideWith((ref) async => profile),
      ], child: Scaffold(body: SingleChildScrollView(padding: const EdgeInsets.all(16), child: child)));

  group('sign-in checkbox', () {
    testWidgets('unticked by default: the code goes by SMS and nothing is saved', (t) async {
      usePhone(t);
      final repo = repoWith();
      await t.pumpWidget(page(repo, PhoneSignIn(onSignedIn: () async {})));
      await settle(t);
      final box = t.widget<CheckboxListTile>(find.byKey(const ValueKey('whatsapp-opt-in')));
      expect(box.value, isFalse);
      expect(find.text('Send OTP and booking updates on WhatsApp'), findsOneWidget);

      await t.enterText(find.byType(TextFormField), '9876543210');
      await t.tap(find.text('Send code'));
      await settle(t);
      verify(() => repo.sendOtp('+919876543210', whatsappOptIn: false)).called(1);
      expect(find.text('Code sent by SMS to ${maskPhone('+919876543210')}'), findsOneWidget);
      await t.enterText(find.byType(TextField), '123456');
      await settle(t);
      verifyNever(() => repo.setWhatsAppOptIn(any()));
    });

    testWidgets('ticked: the code goes by WhatsApp and the choice is saved after sign-in', (t) async {
      usePhone(t);
      final repo = repoWith();
      var signedIn = false;
      await t.pumpWidget(page(repo, PhoneSignIn(onSignedIn: () async => signedIn = true)));
      await settle(t);
      await t.tap(find.byKey(const ValueKey('whatsapp-opt-in')));
      await t.enterText(find.byType(TextFormField), '9876543210');
      await t.tap(find.text('Send code'));
      await settle(t);
      verify(() => repo.sendOtp('+919876543210', whatsappOptIn: true)).called(1);
      expect(find.text('Code sent on WhatsApp to ${maskPhone('+919876543210')}'), findsOneWidget);
      await t.enterText(find.byType(TextField), '123456');
      await settle(t);
      verify(() => repo.setWhatsAppOptIn(true)).called(1);
      expect(signedIn, isTrue);
    });
  });

  group('signed in', () {
    const off = CustomerProfile(id: 'u1', fullName: 'Ravi', phone: '+919876543210');

    testWidgets('Profile has a WhatsApp switch that saves the choice', (t) async {
      usePhone(t);
      final repo = repoWith(userId: 'u1');
      when(() => repo.profile()).thenAnswer((_) async => off);
      await t.pumpWidget(harness(store: store, overrides: [
        retailRepositoryProvider.overrideWithValue(repo),
        profileProvider.overrideWith((ref) async => off),
      ], child: const ProfileScreen()));
      await settle(t);
      final sw = find.byKey(const ValueKey('whatsapp-switch'));
      await t.ensureVisible(sw);
      expect(t.widget<SwitchListTile>(sw).value, isFalse);
      await t.tap(sw);
      await settle(t);
      verify(() => repo.setWhatsAppOptIn(true)).called(1);
    });

    testWidgets('Explore card: Enable turns WhatsApp on; closing hides it for good', (t) async {
      usePhone(t);
      final repo = repoWith(userId: 'u1');
      await t.pumpWidget(page(repo, const WhatsAppPromptCard(), profile: off));
      await settle(t);
      expect(find.text('Get updates on WhatsApp'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('whatsapp-card-enable')));
      await settle(t);
      verify(() => repo.setWhatsAppOptIn(true)).called(1);

      await t.tap(find.byTooltip('Not now'));
      await settle(t);
      expect(find.text('Get updates on WhatsApp'), findsNothing);
      expect(store.whatsappCardDismissed(), isTrue);
    });

    testWidgets('Explore card is not shown to guests', (t) async {
      usePhone(t);
      await t.pumpWidget(page(repoWith(), const WhatsAppPromptCard()));
      await settle(t);
      expect(find.text('Get updates on WhatsApp'), findsNothing);
    });

    testWidgets('Explore card is not shown to customers already on WhatsApp', (t) async {
      usePhone(t);
      await t.pumpWidget(page(repoWith(userId: 'u1'), const WhatsAppPromptCard(),
          profile: const CustomerProfile(id: 'u1', whatsappOptIn: true)));
      await settle(t);
      expect(find.text('Get updates on WhatsApp'), findsNothing);
    });
  });
}
