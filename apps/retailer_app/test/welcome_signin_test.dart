import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:retailer_app/app.dart';
import 'package:retailer_app/data/local_store.dart';
import 'package:retailer_app/state/providers.dart';
import 'package:retailer_app/ui/auth/auth_screen.dart';
import 'package:retailer_app/ui/booking/reserve.dart';
import 'package:retailer_app/ui/bookings/bookings_screen.dart';
import 'package:retailer_app/ui/welcome_screen.dart';
import 'package:shared_data/shared_data.dart';

import 'support.dart';

void main() {
  setUpAll(() => registerFallbackValue(DateTime.utc(2000)));

  late LocalStore store;
  setUp(() async => store = await LocalStore.memory());

  group('first launch', () {
    String startPath(MockRepo repo) {
      final c = ProviderContainer(overrides: [retailRepositoryProvider.overrideWithValue(repo), localStoreProvider.overrideWithValue(store)]);
      addTearDown(c.dispose);
      return c.read(routerProvider).routeInformationProvider.value.uri.path;
    }

    test('a new device that is not signed in opens on Sign in / Sign up', () {
      expect(startPath(mockRepo()), '/welcome');
    });

    test('once answered, or when already signed in, the app opens on Explore as before', () async {
      expect(startPath(mockRepo(userId: 'u1', phone: '+919876543210')), '/');
      await store.setWelcomeSeen();
      expect(startPath(mockRepo()), '/');
    });

    test('the answer is kept on sign-out', () async {
      await store.setWelcomeSeen();
      await store.clearOnSignOut();
      expect(store.welcomeSeen(), isTrue);
    });

    GoRouter router() => GoRouter(initialLocation: '/welcome', routes: [
          GoRoute(path: '/welcome', builder: (_, _) => const WelcomeScreen()),
          GoRoute(path: '/', builder: (_, _) => const Scaffold(body: Text('explore'))),
        ]);

    testWidgets('Sign in page with Skip; Skip opens the app and is remembered', (t) async {
      usePhone(t);
      await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(mockRepo())], router: router()));
      await settle(t);
      expect(find.text('Welcome to ChargeKaro'), findsOneWidget);
      expect(find.text('Sign in'), findsOneWidget);
      expect(find.byKey(const ValueKey('auth-mobile')), findsOneWidget);
      expect(find.byKey(const ValueKey('auth-create-account')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('welcome-skip')));
      await settle(t);
      expect(find.text('explore'), findsOneWidget);
      expect(store.welcomeSeen(), isTrue);
    });

    testWidgets('Telugu', (t) async {
      usePhone(t);
      await t.pumpWidget(harness(store: store, locale: const Locale('te'), overrides: [retailRepositoryProvider.overrideWithValue(mockRepo())], router: router()));
      await settle(t);
      await t.tap(find.byKey(const ValueKey('auth-create-account')));
      await settle(t);
      expect(find.text('ఇప్పటికే ఖాతా ఉందా?'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  });

  group('sign in / create account (email codes)', () {
    MockRepo emailRepo() {
      final repo = mockRepo();
      when(() => repo.emailSignIn).thenReturn(true);
      when(() => repo.googleSignIn).thenReturn(true);
      when(() => repo.sendEmailSignInCode(any())).thenAnswer((_) async {});
      when(() => repo.verifyEmailSignInCode(any(), any(), phone: any(named: 'phone'), name: any(named: 'name'))).thenAnswer((_) async => 'saved');
      when(() => repo.setWhatsAppOptIn(any())).thenAnswer((_) async {});
      return repo;
    }

    Future<void> open(WidgetTester t, MockRepo repo, void Function() onSignedIn) async {
      usePhone(t);
      await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)],
          child: AuthScreen(onSkip: () {}, onSignedIn: () async => onSignedIn())));
      await settle(t);
    }

    testWidgets('sign in: mobile + email, Send code, Verify your email page, code signs in', (t) async {
      final repo = emailRepo();
      var signedIn = 0;
      await open(t, repo, () => signedIn++);
      expect(find.text('Log in with Google'), findsOneWidget);
      await t.enterText(find.byKey(const ValueKey('auth-mobile')), '98765 43210');
      await t.enterText(find.byKey(const ValueKey('signin-email')), 'Sai@Example.com');
      await t.tap(find.byKey(const ValueKey('auth-send-code')));
      await settle(t);
      expect(find.text('Verify your email'), findsOneWidget);
      expect(find.text('sai@example.com'), findsOneWidget);
      expect(find.byKey(const ValueKey('resend-wait')), findsOneWidget);
      verify(() => repo.sendEmailSignInCode('sai@example.com')).called(1);
      await t.enterText(find.byKey(const ValueKey('code-input')), '123456');
      await settle(t);
      verify(() => repo.verifyEmailSignInCode('sai@example.com', '123456', phone: '+919876543210', name: null)).called(1);
      verifyNever(() => repo.setWhatsAppOptIn(any()));
      expect(signedIn, 1);
    });

    testWidgets('create account: name, mobile, email and WhatsApp go with the code', (t) async {
      final repo = emailRepo();
      var signedIn = 0;
      await open(t, repo, () => signedIn++);
      await t.tap(find.byKey(const ValueKey('auth-create-account')));
      await settle(t);
      expect(find.text('New to ChargeKaro?'), findsOneWidget);
      expect(find.text('Continue with Google'), findsOneWidget);
      expect(find.text('Already have an account?'), findsOneWidget);
      // Nothing filled: the form says what is missing.
      await t.tap(find.byKey(const ValueKey('auth-create-submit')));
      await settle(t);
      expect(find.text('Name is required'), findsOneWidget);
      verifyNever(() => repo.sendEmailSignInCode(any()));
      await t.enterText(find.byKey(const ValueKey('auth-name')), 'Sairam Lanka');
      await t.enterText(find.byKey(const ValueKey('auth-mobile')), '9876543210');
      await t.enterText(find.byKey(const ValueKey('signin-email')), 'sai@example.com');
      await t.tap(find.byKey(const ValueKey('auth-whatsapp')));
      await tapVisible(t, find.byKey(const ValueKey('auth-create-submit')));
      await settle(t);
      expect(find.text('Verify your email'), findsOneWidget);
      // Back returns to the filled form.
      await t.tap(find.byKey(const ValueKey('auth-back')));
      await settle(t);
      expect(find.text('Sairam Lanka'), findsOneWidget);
      await tapVisible(t, find.byKey(const ValueKey('auth-create-submit')));
      await settle(t);
      await t.enterText(find.byKey(const ValueKey('code-input')), '654321');
      await settle(t);
      verify(() => repo.verifyEmailSignInCode('sai@example.com', '654321', phone: '+919876543210', name: 'Sairam Lanka')).called(1);
      verify(() => repo.setWhatsAppOptIn(true)).called(1);
      expect(signedIn, 1);
    });

    testWidgets('an email used by a business / admin login: clear message and "Use a different email"', (t) async {
      final repo = emailRepo();
      when(() => repo.sendEmailSignInCode(any())).thenThrow(const AppFailure(FailureKind.unauthenticated, 'not_customer_account', 'No customer account found for this email.'));
      await open(t, repo, () {});
      await t.tap(find.byKey(const ValueKey('auth-create-account')));
      await settle(t);
      expect(find.byKey(const ValueKey('whatsapp-logo')), findsOneWidget);
      await t.enterText(find.byKey(const ValueKey('auth-name')), 'Sairam');
      await t.enterText(find.byKey(const ValueKey('auth-mobile')), '9876543210');
      await t.enterText(find.byKey(const ValueKey('signin-email')), 'owner@example.com');
      await tapVisible(t, find.byKey(const ValueKey('auth-create-submit')));
      await settle(t);
      expect(find.textContaining('use a different email or number here'), findsOneWidget);
      expect(find.text('Resend code'), findsNothing);
      await tapVisible(t, find.byKey(const ValueKey('use-other-email')));
      await settle(t);
      expect(find.byKey(const ValueKey('auth-create')), findsOneWidget, reason: 'back on the filled form');
      expect(find.text('owner@example.com'), findsOneWidget);
    });

    testWidgets('"Already have an account? Sign in" goes back to Sign in', (t) async {
      await open(t, emailRepo(), () {});
      await t.tap(find.byKey(const ValueKey('auth-create-account')));
      await settle(t);
      await tapVisible(t, find.byKey(const ValueKey('auth-go-sign-in')));
      await settle(t);
      expect(find.byKey(const ValueKey('auth-sign-in')), findsOneWidget);
    });
  });

  group('booking needs an account', () {
    Widget app(MockRepo repo, List<String> visited, {required bool signInWorks}) {
      final router = GoRouter(routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => Scaffold(
            body: Consumer(
              builder: (context, ref, _) => Center(child: FilledButton(onPressed: () => continueBooking(context, ref), child: const Text('Book'))),
            ),
          ),
        ),
        GoRoute(
          path: '/sign-in',
          builder: (context, s) {
            visited.add(s.uri.toString());
            return Scaffold(
              body: FilledButton(
                onPressed: () {
                  if (signInWorks) {
                    when(() => repo.signedIn).thenReturn(true);
                    when(() => repo.userId).thenReturn('u1');
                    when(() => repo.sessionPhone).thenReturn('+919876543210');
                  }
                  context.pop(signInWorks);
                },
                child: const Text('done'),
              ),
            );
          },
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

    testWidgets('a guest is sent to sign in, then the booking carries on signed in', (t) async {
      usePhone(t);
      final repo = mockRepo();
      // Stops the flow at the details step, enough to show it moved on.
      when(() => repo.profile()).thenThrow(const AppFailure(FailureKind.network, 'offline', 'offline'));
      final visited = <String>[];
      await t.pumpWidget(app(repo, visited, signInWorks: true));
      await settle(t);
      await t.tap(find.text('Book'));
      await settle(t);
      expect(visited, ['/sign-in?for=booking'], reason: 'no guest details form');
      await t.tap(find.text('done'));
      await settle(t);
      expect(visited, ['/sign-in?for=booking', '/book/details?only=name,terms']);
    });

    testWidgets('backing out of sign-in stays on the slot page', (t) async {
      usePhone(t);
      final visited = <String>[];
      await t.pumpWidget(app(mockRepo(), visited, signInWorks: false));
      await settle(t);
      await t.tap(find.text('Book'));
      await settle(t);
      await t.tap(find.text('done'));
      await settle(t);
      expect(visited, ['/sign-in?for=booking']);
      expect(find.text('Book'), findsOneWidget);
    });

    testWidgets('the sign-in screen opened for booking says why', (t) async {
      usePhone(t);
      await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(mockRepo())], child: const SignInScreen(forBooking: true)));
      await settle(t);
      expect(find.text('Sign in or sign up to book this slot. Your chosen time is kept.'), findsOneWidget);
      expect(find.byKey(const ValueKey('welcome-skip')), findsNothing, reason: 'Skip is only on first launch');
    });
  });
}
