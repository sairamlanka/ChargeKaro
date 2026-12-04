import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:retailer_app/data/local_store.dart';
import 'package:retailer_app/data/models.dart';
import 'package:retailer_app/data/whatsapp_otp.dart';
import 'package:retailer_app/state/booking_flow.dart';
import 'package:retailer_app/state/providers.dart';
import 'package:retailer_app/ui/booking/verify_screen.dart';
import 'package:retailer_app/ui/profile/verify_email_screen.dart';

import 'support.dart';

const phone = '+919876543210';

Map<String, dynamic> draftJson({String email = ''}) => BookingDraft(
      stationId: 'st1',
      stationName: 'Banjara EV Hub',
      stationAddress: 'Road 12',
      latitude: 17.41,
      longitude: 78.44,
      connector: null,
      connectorLabel: 'Any',
      start: DateTime.now().add(const Duration(days: 1)),
      end: DateTime.now().add(const Duration(days: 1, minutes: 30)),
      displayedFeePaise: 1200,
      idempotencyKey: newIdempotencyKey(),
      updatedAt: DateTime.now(),
      fullName: 'Ravi',
      phone: phone,
      email: email,
      termsAccepted: true,
    ).toJson();

MockRepo flowRepo({CustomerProfile? profile}) {
  final repo = mockRepo();
  when(() => repo.whatsappOtp).thenReturn(false);
  when(() => repo.sendOtp(any(), whatsappOptIn: any(named: 'whatsappOptIn'))).thenAnswer((_) async => OtpSent.sms);
  when(() => repo.devOtpCode(any())).thenAnswer((_) async => null);
  when(() => repo.verifyOtp(any(), any())).thenAnswer((_) async {});
  when(() => repo.profile()).thenAnswer((_) async => profile);
  when(() => repo.updateProfile(
        fullName: any(named: 'fullName'),
        receiptEmail: any(named: 'receiptEmail'),
        clearReceiptEmail: any(named: 'clearReceiptEmail'),
        prefs: any(named: 'prefs'),
        locale: any(named: 'locale'),
      )).thenAnswer((_) async {});
  when(() => repo.sendEmailCode()).thenAnswer((_) async => false);
  when(() => repo.confirmEmailCode(any())).thenAnswer((_) async {});
  return repo;
}

void main() {
  late LocalStore store;
  setUp(() async => store = await LocalStore.memory());

  group('registration in the booking flow', () {
    Future<List<String>> pumpVerify(WidgetTester t, MockRepo repo, {String email = ''}) async {
      usePhone(t);
      await store.saveDraft(draftJson(email: email));
      final reserved = <String>[];
      await t.pumpWidget(harness(
        store: store,
        overrides: [retailRepositoryProvider.overrideWithValue(repo)],
        child: VerifyScreen(
          reserve: (context, ref, {recordConsents = true}) async {
            reserved.add('reserved');
            return true;
          },
        ),
      ));
      await settle(t);
      await t.enterText(find.byType(TextField).first, '123456');
      await settle(t);
      return reserved;
    }

    testWidgets('with an email: the email code follows the phone code, then booking continues', (t) async {
      const p = CustomerProfile(id: 'u1', fullName: 'Ravi', phone: phone, receiptEmail: 'ravi@example.com');
      final repo = flowRepo(profile: p);
      final reserved = await pumpVerify(t, repo, email: 'ravi@example.com');
      expect(find.byKey(const ValueKey('booking-email-step')), findsOneWidget);
      expect(reserved, isEmpty, reason: 'waits for the email code (or Verify later)');
      verify(() => repo.sendEmailCode()).called(1);
      await t.enterText(find.byKey(const ValueKey('code-input')), '654321');
      await settle(t);
      verify(() => repo.confirmEmailCode('654321')).called(1);
      expect(reserved, ['reserved']);
      expect(store.emailPromptShown('u1:ravi@example.com'), isTrue, reason: 'no extra sheet later');
    });

    testWidgets('with an email: Verify later continues without the code', (t) async {
      const p = CustomerProfile(id: 'u1', fullName: 'Ravi', phone: phone, receiptEmail: 'ravi@example.com');
      final repo = flowRepo(profile: p);
      final reserved = await pumpVerify(t, repo, email: 'ravi@example.com');
      await t.tap(find.byKey(const ValueKey('verify-later')));
      await settle(t);
      expect(reserved, ['reserved']);
      verifyNever(() => repo.confirmEmailCode(any()));
    });

    testWidgets('without an email: phone only, straight on to booking', (t) async {
      const p = CustomerProfile(id: 'u1', fullName: 'Ravi', phone: phone);
      final repo = flowRepo(profile: p);
      final reserved = await pumpVerify(t, repo);
      expect(find.byKey(const ValueKey('booking-email-step')), findsNothing);
      expect(reserved, ['reserved']);
      verifyNever(() => repo.sendEmailCode());
    });
  });

  group('after login without an email', () {
    const noEmail = CustomerProfile(id: 'u1', fullName: 'Ravi', phone: phone);

    Widget app(MockRepo repo) {
      final router = GoRouter(routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Scaffold(body: Column(children: [EmailVerifyPrompt(), ProfileTabIcon(selected: false)])),
        ),
        GoRoute(path: '/profile/verify-email', builder: (_, s) => Scaffold(body: Text('verify ${s.uri.queryParameters['send']}'))),
      ]);
      return harness(store: store, router: router, overrides: [
        retailRepositoryProvider.overrideWithValue(repo),
        profileProvider.overrideWith((ref) async => noEmail),
      ]);
    }

    testWidgets('Add your email: the address is saved and the code screen opens', (t) async {
      usePhone(t);
      final repo = flowRepo();
      await t.pumpWidget(app(repo));
      await settle(t);
      expect(find.text('Add your email'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('email-sheet-send')));
      await settle(t);
      expect(find.text('Add your email'), findsOneWidget, reason: 'an address is required');
      await t.enterText(find.byKey(const ValueKey('email-sheet-field')), 'ravi@example.com');
      await t.tap(find.byKey(const ValueKey('email-sheet-send')));
      await settle(t);
      verify(() => repo.updateProfile(receiptEmail: 'ravi@example.com')).called(1);
      expect(find.text('verify 1'), findsOneWidget);
    });

    testWidgets('dot shows until the sheet is answered; Later hides both for good', (t) async {
      usePhone(t);
      await t.pumpWidget(app(flowRepo()));
      await settle(t);
      expect(find.byKey(const ValueKey('email-dot')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('email-sheet-later')));
      await settle(t);
      expect(find.text('Add your email'), findsNothing);
      expect(find.byKey(const ValueKey('email-dot')), findsNothing);
      expect(store.emailPromptShown('u1:none'), isTrue);
    });
  });
}
