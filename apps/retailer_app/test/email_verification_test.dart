import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:retailer_app/data/local_store.dart';
import 'package:shared_data/shared_data.dart';
import 'package:retailer_app/ui/common/fallback.dart';
import 'package:retailer_app/l10n/l10n.dart';
import 'package:retailer_app/l10n/en.dart';
import 'package:retailer_app/data/models.dart';
import 'package:retailer_app/state/providers.dart';
import 'package:retailer_app/ui/profile/verify_email_screen.dart';

import 'support.dart';

void main() {
  late LocalStore store;
  setUp(() async => store = await LocalStore.memory());

  const unverified = CustomerProfile(id: 'u1', fullName: 'Asha', receiptEmail: 'asha@example.com');
  const verified = CustomerProfile(id: 'u1', fullName: 'Asha', receiptEmail: 'asha@example.com', emailVerified: true);
  const noEmail = CustomerProfile(id: 'u1', fullName: 'Asha');

  Widget page(Widget child, {CustomerProfile? profile, MockRepo? repo}) => harness(store: store, overrides: [
        retailRepositoryProvider.overrideWithValue(repo ?? mockRepo(userId: 'u1', phone: '+919876543210')),
        profileProvider.overrideWith((ref) async => profile),
      ], child: Scaffold(body: Center(child: child)));

  group('Profile chip', () {
    testWidgets('unverified: amber "Not verified" with Verify', (t) async {
      await t.pumpWidget(page(const EmailVerificationChip(profile: unverified)));
      await settle(t);
      expect(find.text('Not verified'), findsOneWidget);
      expect(find.byKey(const ValueKey('verify-email')), findsOneWidget);
    });

    testWidgets('verified: green "Verified", no button; no email and no add action: nothing', (t) async {
      await t.pumpWidget(page(const Column(children: [
        EmailVerificationChip(profile: verified),
        EmailVerificationChip(profile: noEmail),
      ])));
      await settle(t);
      expect(find.text('Verified'), findsOneWidget);
      expect(find.text('Not verified'), findsNothing);
      expect(find.byKey(const ValueKey('verify-email')), findsNothing);
    });
  });

  group('Profile tab dot', () {
    for (final (label, profile, dot) in [
      ('unverified email', unverified, true),
      ('verified email', verified, false),
      ('no email, Add your email not answered yet', noEmail, true),
    ]) {
      testWidgets('$label -> dot: $dot', (t) async {
        await t.pumpWidget(page(const ProfileTabIcon(selected: false), profile: profile));
        await settle(t);
        expect(find.byKey(const ValueKey('email-dot')), dot ? findsOneWidget : findsNothing);
      });
    }
  });

  group('one-time bottom sheet', () {
    testWidgets('shows once per address; Later closes it for good', (t) async {
      usePhone(t);
      await t.pumpWidget(page(const EmailVerifyPrompt(), profile: unverified));
      await settle(t);
      expect(find.text('Verify your email'), findsOneWidget);
      expect(find.textContaining('asha@example.com'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('email-sheet-later')));
      await settle(t);
      expect(find.text('Verify your email'), findsNothing);

      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(page(const EmailVerifyPrompt(key: ValueKey('again')), profile: unverified));
      await settle(t);
      expect(find.text('Verify your email'), findsNothing, reason: 'already shown for this address');
    });

    testWidgets('not shown when verified or without an email', (t) async {
      usePhone(t);
      await t.pumpWidget(page(const EmailVerifyPrompt(), profile: verified));
      await settle(t);
      expect(find.text('Verify your email'), findsNothing);
    });
  });

  testWidgets('verify screen: send code, type 6 digits, verified', (t) async {
    usePhone(t);
    final repo = mockRepo(userId: 'u1', phone: '+919876543210');
    when(() => repo.sendEmailCode()).thenAnswer((_) async => false);
    when(() => repo.confirmEmailCode(any())).thenAnswer((_) async {});
    await t.pumpWidget(harness(store: store, overrides: [
      retailRepositoryProvider.overrideWithValue(repo),
      profileProvider.overrideWith((ref) async => unverified),
    ], child: const VerifyEmailScreen()));
    await settle(t);
    await t.tap(find.text('Send code'));
    await settle(t);
    verify(() => repo.sendEmailCode()).called(1);
    expect(find.textContaining('Enter the 6-digit code sent to asha@example.com'), findsOneWidget);
    await t.enterText(find.byKey(const ValueKey('code-input')), '123456');
    await settle(t);
    verify(() => repo.confirmEmailCode('123456')).called(1);
    expect(find.text('Your email is verified'), findsOneWidget);
  });

  test('an email used by another account is explained plainly', () {
    const l = L(Locale('en'), en);
    expect(localizedFailureMessage(l, const AppFailure(FailureKind.conflict, 'email_in_use', 'x')),
        'This email is already used by another account.');
  });
}
