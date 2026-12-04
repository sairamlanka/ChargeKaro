import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:retailer_app/data/local_store.dart';
import 'package:retailer_app/state/providers.dart';
import 'package:retailer_app/ui/booking/phone_verification.dart';
import 'package:retailer_app/ui/booking/reserve.dart';
import 'package:shared_data/shared_data.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthChangeEvent, AuthState;

import 'support.dart';

void main() {
  setUpAll(() => registerFallbackValue(DateTime.utc(2000)));

  late LocalStore store;
  setUp(() async => store = await LocalStore.memory());

  group('Continue with Google', () {
    testWidgets('shown above the form with an OR line when GOOGLE_SIGN_IN is on', (t) async {
      usePhone(t);
      final repo = mockRepo();
      when(() => repo.googleSignIn).thenReturn(true);
      await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)],
          child: Scaffold(body: PhoneSignIn(onSignedIn: () async {}))));
      await settle(t);
      expect(find.text('Continue with Google'), findsOneWidget);
      expect(find.text('OR'), findsOneWidget);
      expect(find.byType(GoogleGLogo), findsOneWidget);
      // Google first, then the mobile field.
      expect(t.getTopLeft(find.text('Continue with Google')).dy, lessThan(t.getTopLeft(find.text('Mobile number')).dy));
    });

    testWidgets('also on the email sign-in form', (t) async {
      usePhone(t);
      final repo = mockRepo();
      when(() => repo.googleSignIn).thenReturn(true);
      when(() => repo.emailSignIn).thenReturn(true);
      await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)],
          child: Scaffold(body: PhoneSignIn(onSignedIn: () async {}))));
      await settle(t);
      expect(find.text('Continue with Google'), findsOneWidget);
      expect(find.byKey(const ValueKey('signin-email')), findsOneWidget);
    });

    testWidgets('email sign-in also asks for the mobile (required, saved without a code)', (t) async {
      usePhone(t);
      final repo = mockRepo();
      when(() => repo.emailSignIn).thenReturn(true);
      when(() => repo.sendEmailSignInCode(any())).thenAnswer((_) async {});
      when(() => repo.verifyEmailSignInCode(any(), any(), phone: any(named: 'phone'), name: any(named: 'name')))
          .thenAnswer((_) async => 'saved');
      await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)],
          child: Scaffold(body: SingleChildScrollView(child: PhoneSignIn(onSignedIn: () async {})))));
      await settle(t);
      await t.enterText(find.byKey(const ValueKey('signin-email')), 'ravi@example.com');
      await t.tap(find.text('Send code'));
      await settle(t);
      expect(find.text('Mobile number is required'), findsOneWidget, reason: 'mobile is required');
      verifyNever(() => repo.sendEmailSignInCode(any()));
      await t.enterText(find.byType(TextFormField).first, '98765 43210');
      await t.tap(find.text('Send code'));
      await settle(t);
      verify(() => repo.sendEmailSignInCode('ravi@example.com')).called(1);
      await t.enterText(find.byKey(const ValueKey('code-input')), '123456');
      await settle(t);
      verify(() => repo.verifyEmailSignInCode('ravi@example.com', '123456', phone: '+919876543210', name: null)).called(1);
    });

    testWidgets('hidden when the build has it off', (t) async {
      usePhone(t);
      final repo = mockRepo();
      await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)],
          child: Scaffold(body: PhoneSignIn(onSignedIn: () async {}))));
      await settle(t);
      expect(find.text('Continue with Google'), findsNothing);
      expect(find.text('OR'), findsNothing);
    });

    testWidgets('opens Google; when the browser returns signed in, checks the account and finishes', (t) async {
      usePhone(t);
      final auth = StreamController<AuthState>.broadcast();
      addTearDown(auth.close);
      final repo = mockRepo();
      when(() => repo.googleSignIn).thenReturn(true);
      when(() => repo.authChanges).thenAnswer((_) => auth.stream);
      when(() => repo.startGoogleSignIn()).thenAnswer((_) async {});
      when(() => repo.finishGoogleSignIn()).thenAnswer((_) async {});
      var signedIn = 0;
      await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)],
          child: Scaffold(body: PhoneSignIn(onSignedIn: () async => signedIn++))));
      await settle(t);
      await t.tap(find.byKey(const ValueKey('continue-with-google')));
      await settle(t);
      verify(() => repo.startGoogleSignIn()).called(1);
      expect(signedIn, 0, reason: 'nothing until the browser comes back');
      auth.add(AuthState(AuthChangeEvent.signedIn, null));
      await settle(t);
      verify(() => repo.finishGoogleSignIn()).called(1);
      expect(signedIn, 1);
    });

    testWidgets('a business or admin login is refused like with codes', (t) async {
      usePhone(t);
      final auth = StreamController<AuthState>.broadcast();
      addTearDown(auth.close);
      final repo = mockRepo();
      when(() => repo.googleSignIn).thenReturn(true);
      when(() => repo.authChanges).thenAnswer((_) => auth.stream);
      when(() => repo.startGoogleSignIn()).thenAnswer((_) async {});
      when(() => repo.finishGoogleSignIn()).thenThrow(const AppFailure(FailureKind.unauthenticated, 'not_customer_account', 'No customer account found.'));
      var signedIn = 0;
      await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)],
          child: Scaffold(body: PhoneSignIn(onSignedIn: () async => signedIn++))));
      await settle(t);
      await t.tap(find.byKey(const ValueKey('continue-with-google')));
      await settle(t);
      auth.add(AuthState(AuthChangeEvent.signedIn, null));
      await settle(t);
      expect(signedIn, 0);
      expect(find.textContaining('can\'t be used for a customer account'), findsOneWidget);
    });

    testWidgets('provider not turned on: a plain message, the button works again', (t) async {
      usePhone(t);
      final repo = mockRepo();
      when(() => repo.googleSignIn).thenReturn(true);
      when(() => repo.startGoogleSignIn())
          .thenThrow(const AppFailure(FailureKind.server, 'google_unavailable', 'Google sign-in could not be opened.'));
      await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)],
          child: Scaffold(body: PhoneSignIn(onSignedIn: () async {}))));
      await settle(t);
      await t.tap(find.byKey(const ValueKey('continue-with-google')));
      await settle(t);
      expect(find.textContaining("Google sign-in isn't available right now"), findsOneWidget);
      final button = t.widget<OutlinedButton>(find.byKey(const ValueKey('continue-with-google')));
      expect(button.onPressed, isNotNull);
    });
  });

  group('Mobile number at booking (Google sign-up)', () {
    /// Signed in with Google: no mobile until the popup saves one.
    MockRepo googleUser({required bool phoneChannels}) {
      final repo = mockRepo(userId: 'u1');
      String? phone;
      when(() => repo.sessionPhone).thenAnswer((_) => phone);
      when(() => repo.sessionPhoneVerified).thenReturn(false);
      when(() => repo.canVerifyPhone).thenReturn(phoneChannels);
      when(() => repo.emailSignIn).thenReturn(!phoneChannels);
      when(() => repo.whatsappOtp).thenReturn(false);
      when(() => repo.setUnverifiedPhone(any())).thenAnswer((inv) async => phone = inv.positionalArguments.first as String);
      when(() => repo.changePhone(any())).thenAnswer((_) async {});
      when(() => repo.devOtpCode(any())).thenAnswer((_) async => null);
      when(() => repo.confirmPhoneChange(any(), any())).thenAnswer((inv) async => phone = inv.positionalArguments.first as String);
      // Stop the flow right after the popup: the details step is enough to
      // show it moved on.
      when(() => repo.profile()).thenThrow(const AppFailure(FailureKind.network, 'offline', 'offline'));
      return repo;
    }

    Widget app(MockRepo repo, List<String> visited) {
      final router = GoRouter(routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => Scaffold(
            body: Consumer(
              builder: (context, ref, _) => Center(
                child: FilledButton(onPressed: () => continueBooking(context, ref), child: const Text('Book')),
              ),
            ),
          ),
        ),
        GoRoute(
          path: '/book/details',
          builder: (_, s) {
            visited.add(s.uri.toString());
            return const Scaffold(body: Text('details'));
          },
        ),
      ]);
      return harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)], router: router);
    }

    testWidgets('email-only mode: the popup asks for the mobile and saves it on the account', (t) async {
      usePhone(t);
      final repo = googleUser(phoneChannels: false);
      final visited = <String>[];
      await t.pumpWidget(app(repo, visited));
      await settle(t);
      await t.tap(find.text('Book'));
      await settle(t);
      expect(find.byKey(const ValueKey('add-mobile-sheet')), findsOneWidget);
      expect(find.text('Add your mobile number'), findsOneWidget);
      await t.enterText(find.byType(TextFormField), '98765 43210');
      await t.tap(find.byKey(const ValueKey('add-mobile-continue')));
      await settle(t);
      verify(() => repo.setUnverifiedPhone('+919876543210')).called(1);
      expect(find.byKey(const ValueKey('add-mobile-sheet')), findsNothing);
      expect(visited, ['/book/details?only=name,terms'], reason: 'carried on as a signed-in customer');
    });

    testWidgets('SMS / WhatsApp on: the number is verified with a code and linked', (t) async {
      usePhone(t);
      final repo = googleUser(phoneChannels: true);
      final visited = <String>[];
      await t.pumpWidget(app(repo, visited));
      await settle(t);
      await t.tap(find.text('Book'));
      await settle(t);
      await t.enterText(find.byType(TextFormField), '9876543210');
      await t.tap(find.byKey(const ValueKey('add-mobile-continue')));
      await settle(t);
      verify(() => repo.changePhone('+919876543210')).called(1);
      verifyNever(() => repo.sendOtp(any(), whatsappOptIn: any(named: 'whatsappOptIn')));
      expect(find.text('Verify your mobile number'), findsOneWidget);
      await t.enterText(find.byType(TextField).last, '123456');
      await settle(t);
      verify(() => repo.confirmPhoneChange('+919876543210', '123456')).called(1);
      expect(find.byKey(const ValueKey('add-mobile-sheet')), findsNothing);
      expect(visited, ['/book/details?only=name,terms']);
    });

    testWidgets('closing the popup stays on the slot page', (t) async {
      usePhone(t);
      final repo = googleUser(phoneChannels: false);
      final visited = <String>[];
      await t.pumpWidget(app(repo, visited));
      await settle(t);
      await t.tap(find.text('Book'));
      await settle(t);
      await t.tapAt(const Offset(10, 10));
      await settle(t);
      expect(find.byKey(const ValueKey('add-mobile-sheet')), findsNothing);
      expect(visited, isEmpty);
      verifyNever(() => repo.setUnverifiedPhone(any()));
    });

    testWidgets('an account that already has a mobile gets no popup', (t) async {
      usePhone(t);
      final repo = googleUser(phoneChannels: false);
      when(() => repo.sessionPhone).thenReturn('+919876543210');
      final visited = <String>[];
      await t.pumpWidget(app(repo, visited));
      await settle(t);
      await t.tap(find.text('Book'));
      await settle(t);
      expect(find.byKey(const ValueKey('add-mobile-sheet')), findsNothing);
      expect(visited, ['/book/details?only=name,terms']);
    });
  });
}
