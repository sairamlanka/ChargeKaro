import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:retailer_app/data/local_store.dart';
import 'package:retailer_app/data/location_service.dart';
import 'package:retailer_app/data/models.dart';
import 'package:retailer_app/data/whatsapp_otp.dart';
import 'package:retailer_app/state/booking_flow.dart';
import 'package:retailer_app/state/providers.dart';
import 'package:retailer_app/state/search.dart';
import 'package:retailer_app/ui/booking/phone_verification.dart';
import 'package:retailer_app/ui/booking/verify_screen.dart';
import 'package:retailer_app/ui/explore/explore_screen.dart';

import 'support.dart';

const phone = '+919876543210';

void main() {
  setUpAll(() => registerFallbackValue(DateTime.utc(2000)));

  late LocalStore store;
  setUp(() async => store = await LocalStore.memory());

  group('1. WhatsApp box', () {
    MockRepo repoForSignIn() {
      final repo = mockRepo();
      when(() => repo.whatsappOtp).thenReturn(true);
      when(() => repo.sendOtp(any(), whatsappOptIn: any(named: 'whatsappOptIn'))).thenAnswer((_) async => const OtpSent(OtpChannel.whatsapp));
      when(() => repo.devOtpCode(any())).thenAnswer((_) async => null);
      return repo;
    }

    testWidgets('a number known to be opted in shows a line instead of the checkbox and uses WhatsApp', (t) async {
      usePhone(t);
      await store.rememberWhatsAppOptIn(phone, true);
      final repo = repoForSignIn();
      await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)],
          child: Scaffold(body: PhoneSignIn(onSignedIn: () async {}))));
      await settle(t);
      expect(find.byKey(const ValueKey('whatsapp-opt-in')), findsOneWidget, reason: 'empty number: unknown');
      await t.enterText(find.byType(TextFormField), '9876543210');
      await settle(t);
      expect(find.byKey(const ValueKey('whatsapp-opt-in')), findsNothing);
      expect(find.text('Your code will be sent on WhatsApp.'), findsOneWidget);
      await t.tap(find.text('Send code'));
      await settle(t);
      verify(() => repo.sendOtp(phone, whatsappOptIn: true)).called(1);
    });

    test('the device keeps only a hash of the number, and forgets it when turned off', () async {
      await store.rememberWhatsAppOptIn(phone, true);
      expect(store.knownWhatsAppOptIn(phone), isTrue);
      expect(store.knownWhatsAppOptIn('+919876543211'), isFalse);
      await store.clearOnSignOut();
      expect(store.knownWhatsAppOptIn(phone), isTrue, reason: 'a preference, kept on sign-out');
      await store.rememberWhatsAppOptIn(phone, false);
      expect(store.knownWhatsAppOptIn(phone), isFalse);
    });

    testWidgets('WhatsApp switched off in this build: no checkbox at all', (t) async {
      usePhone(t);
      final repo = repoForSignIn();
      when(() => repo.whatsappAvailable).thenReturn(false);
      await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)],
          child: Scaffold(body: PhoneSignIn(onSignedIn: () async {}))));
      await settle(t);
      expect(find.byKey(const ValueKey('whatsapp-opt-in')), findsNothing);
    });
  });

  group('2 and 3. Near Me first, charger once', () {
    MockRepo nearRepo() {
      final repo = mockRepo();
      when(() => repo.searchStations(any(), any(), any())).thenAnswer((_) async => SearchResult.fromJson({
            'in_service_area': true,
            'radius_km': 5,
            'stations': [
              {...stationJson(id: 'near1'), 'name': 'Madhapur Charge Point', 'distance_km': 0.8},
            ],
          }));
      when(() => repo.drivingDistances(any(), any(), any())).thenAnswer((_) async => const <String, DrivingDistance>{});
      return repo;
    }

    Widget app(MockRepo repo) => harness(store: store, autoNearMe: true, overrides: [
          retailRepositoryProvider.overrideWithValue(repo),
          locationServiceProvider.overrideWithValue(FakeLocation(LocationFound(17.45, 78.39, accuracyMeters: 20, timestamp: DateTime.now()))),
        ], child: const Scaffold(body: NearMeAutoStart()));

    testWidgets('first open: which charger, why location, then nearby stations', (t) async {
      usePhone(t);
      final repo = nearRepo();
      await t.pumpWidget(app(repo));
      await settle(t);
      expect(find.text('Which connector does your car use?'), findsOneWidget);
      await t.tap(find.text('Not sure? Show all stations'));
      await settle(t);
      expect(store.connectorChoice(), 'any');
      expect(find.text('Find chargers near you'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('location-allow')));
      await settle(t);
      verify(() => repo.searchStations(17.45, 78.39, any())).called(1);
      expect(store.locationExplained(), isTrue);
    });

    testWidgets('later opens: no questions, straight to nearby stations with the saved charger', (t) async {
      usePhone(t);
      await store.setConnectorChoice('ccs2');
      await store.setLocationExplained();
      final repo = nearRepo();
      await t.pumpWidget(app(repo));
      await settle(t);
      expect(find.text('Which connector does your car use?'), findsNothing);
      expect(find.text('Find chargers near you'), findsNothing);
      verify(() => repo.searchStations(17.45, 78.39, any())).called(1);
    });

    test('Near Me is the default search', () => expect(const SearchState().mode, SearchMode.nearby));
  });

  group('4. Email-only sign-in (OTP_CHANNELS=email)', () {
    MockRepo emailRepo() {
      final repo = mockRepo();
      when(() => repo.emailSignIn).thenReturn(true);
      when(() => repo.whatsappAvailable).thenReturn(false);
      when(() => repo.otpChannels).thenReturn(OtpChannels.parse('email'));
      when(() => repo.sendEmailSignInCode(any())).thenAnswer((_) async {});
      when(() => repo.verifyEmailSignInCode(any(), any(), phone: any(named: 'phone'), name: any(named: 'name')))
          .thenAnswer((_) async => 'saved');
      when(() => repo.profile()).thenAnswer((_) async => const CustomerProfile(id: 'u1', fullName: 'Ravi', phone: phone, email: 'ravi@example.com'));
      when(() => repo.updateProfile(
            fullName: any(named: 'fullName'),
            receiptEmail: any(named: 'receiptEmail'),
            clearReceiptEmail: any(named: 'clearReceiptEmail'),
            prefs: any(named: 'prefs'),
            locale: any(named: 'locale'),
          )).thenAnswer((_) async {});
      return repo;
    }

    test('OTP_CHANNELS parsing', () {
      expect(OtpChannels.parse('').emailSignIn, isFalse);
      expect(OtpChannels.parse('email').emailSignIn, isTrue);
      expect(OtpChannels.parse(' Email , whatsapp').emailSignIn, isFalse);
      expect(OtpChannels.parse('email,sms').sms, isTrue);
    });

    testWidgets('sign in asks for an email, sends the code by email and signs in', (t) async {
      usePhone(t);
      final repo = emailRepo();
      var signedIn = false;
      await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)],
          child: Scaffold(body: SingleChildScrollView(child: PhoneSignIn(onSignedIn: () async => signedIn = true)))));
      await settle(t);
      expect(find.byKey(const ValueKey('signin-email')), findsOneWidget);
      expect(find.byKey(const ValueKey('whatsapp-opt-in')), findsNothing);
      // The mobile is required too (saved without a code for now).
      await t.enterText(find.byType(TextFormField).first, '9876543210');
      await t.enterText(find.byKey(const ValueKey('signin-email')), 'Ravi@Example.com');
      await t.tap(find.text('Send code'));
      await settle(t);
      verify(() => repo.sendEmailSignInCode('ravi@example.com')).called(1);
      await t.enterText(find.byKey(const ValueKey('code-input')), '123456');
      await settle(t);
      verify(() => repo.verifyEmailSignInCode('ravi@example.com', '123456', phone: '+919876543210', name: null)).called(1);
      expect(signedIn, isTrue);
    });

    testWidgets('booking: the email code signs in with the mobile and name, then reserves', (t) async {
      usePhone(t);
      final repo = emailRepo();
      await store.saveDraft(BookingDraft(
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
        email: 'ravi@example.com',
        termsAccepted: true,
      ).toJson());
      var reserved = 0;
      await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)], child: VerifyScreen(
        reserve: (context, ref, {recordConsents = true}) async {
          reserved++;
          return true;
        },
      )));
      await settle(t);
      expect(find.byKey(const ValueKey('email-otp-panel')), findsOneWidget);
      verify(() => repo.sendEmailSignInCode('ravi@example.com')).called(1);
      await t.enterText(find.byKey(const ValueKey('code-input')), '654321');
      await settle(t);
      verify(() => repo.verifyEmailSignInCode('ravi@example.com', '654321', phone: phone, name: 'Ravi')).called(1);
      expect(reserved, 1);
    });
  });
}
