import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:retailer_app/data/local_store.dart';
import 'package:retailer_app/data/models.dart' show maskPhone;
import 'package:retailer_app/data/whatsapp_otp.dart';
import 'package:retailer_app/l10n/en.dart';
import 'package:retailer_app/l10n/l10n.dart';
import 'package:retailer_app/state/providers.dart';
import 'package:retailer_app/ui/booking/phone_verification.dart';
import 'package:retailer_app/ui/common/fallback.dart';
import 'package:shared_data/shared_data.dart';

import 'support.dart';

void main() {
  late LocalStore store;
  setUp(() async => store = await LocalStore.memory());

  const phone = '+919876543210';

  MockRepo whatsappRepo({OtpSent sent = const OtpSent(OtpChannel.whatsapp, smsFallbackAfter: Duration(seconds: 20))}) {
    final repo = mockRepo();
    when(() => repo.whatsappOtp).thenReturn(true);
    when(() => repo.sendOtp(any(), whatsappOptIn: any(named: 'whatsappOptIn'))).thenAnswer((_) async => sent);
    when(() => repo.setWhatsAppOptIn(any())).thenAnswer((_) async {});
    when(() => repo.resendOtpBySms(any())).thenAnswer((_) async => OtpSent.sms);
    when(() => repo.devOtpCode(any())).thenAnswer((_) async => null);
    when(() => repo.verifyOtp(any(), any())).thenAnswer((_) async {});
    return repo;
  }

  Future<void> pumpPanel(WidgetTester t, MockRepo repo, {Future<void> Function()? onVerified}) async {
    usePhone(t);
    await t.pumpWidget(harness(store: store, overrides: [
      retailRepositoryProvider.overrideWithValue(repo),
    ], child: Scaffold(body: Padding(
      padding: const EdgeInsets.all(16),
      child: OtpPanel(phone: phone, onVerified: onVerified ?? () async {}),
    ))));
    await settle(t);
  }

  testWidgets('code on WhatsApp; "Send by SMS instead" after 20 s sends it by SMS once', (t) async {
    final repo = whatsappRepo();
    await pumpPanel(t, repo);
    verify(() => repo.sendOtp(phone, whatsappOptIn: false)).called(1);
    expect(find.text('Code sent on WhatsApp to ${maskPhone(phone)}'), findsOneWidget);
    expect(find.text('Send by SMS instead'), findsNothing);

    await t.pump(const Duration(seconds: 21));
    await t.pump();
    expect(find.text('Send by SMS instead'), findsOneWidget);

    await t.tap(find.text('Send by SMS instead'));
    await settle(t);
    verify(() => repo.resendOtpBySms(phone)).called(1);
    expect(find.text('Code sent by SMS to ${maskPhone(phone)}'), findsOneWidget);
    expect(find.text('Send by SMS instead'), findsNothing);
  });

  testWidgets('WhatsApp failed: the code went by SMS and no SMS link is offered', (t) async {
    final repo = whatsappRepo(sent: OtpSent.sms);
    await pumpPanel(t, repo);
    expect(find.text('Code sent by SMS to ${maskPhone(phone)}'), findsOneWidget);
    await t.pump(const Duration(seconds: 25));
    expect(find.text('Send by SMS instead'), findsNothing);
  });

  testWidgets('typing the code verifies it', (t) async {
    var signedIn = false;
    final repo = whatsappRepo();
    await pumpPanel(t, repo, onVerified: () async => signedIn = true);
    await t.enterText(find.byType(TextField), '123456');
    await settle(t);
    verify(() => repo.verifyOtp(phone, '123456')).called(1);
    expect(signedIn, isTrue);
  });

  testWidgets('rate limits read as friendly messages', (t) async {
    final repo = whatsappRepo();
    when(() => repo.sendOtp(any(), whatsappOptIn: any(named: 'whatsappOptIn'))).thenThrow(const AppFailure(FailureKind.server, 'otp_wait', 'x'));
    await pumpPanel(t, repo);
    expect(find.text(en[K.otpWait]!), findsOneWidget);
  });

  test('server error codes map to OTP strings', () {
    const l = L(Locale('en'), en);
    String shown(String code) => localizedFailureMessage(l, AppFailure(FailureKind.server, code, 'x'));
    expect(shown('otp_rate_limited'), en[K.otpTooMany]);
    expect(shown('otp_too_many_attempts'), en[K.otpTooManyAttempts]);
    expect(shown('otp_invalid'), en[K.otpWrong]);
    expect(shown('sms_already_sent'), en[K.otpSmsAlreadySent]);
    expect(shown('demo_number_not_allowed'), en[K.otpDemoNumber]);
    expect(OtpProviderConfig.whatsapp, isFalse, reason: 'off unless the build sets OTP_PROVIDER=whatsapp');
    expect(OtpSent.fromJson({'channel': 'whatsapp', 'sms_fallback_after': 20}).smsFallbackAfter, const Duration(seconds: 20));
  });
}
