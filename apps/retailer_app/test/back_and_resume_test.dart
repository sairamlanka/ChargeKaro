import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:retailer_app/app.dart';
import 'package:retailer_app/data/local_store.dart';
import 'package:retailer_app/l10n/l10n.dart';
import 'package:retailer_app/state/providers.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_ui/shared_ui.dart';

import 'support.dart';

/// The app's router, back button and "press back again" message, as
/// RetailApp wires them.
Widget _app(LocalStore store, MockRepo repo) => ProviderScope(
      retry: (_, _) => null,
      overrides: [
        localStoreProvider.overrideWithValue(store),
        autoNearMeProvider.overrideWithValue(false),
        connectorTypesProvider.overrideWith((ref) async => testConnectors),
        askChargeNeedsProvider.overrideWithValue(false),
        evModelsProvider.overrideWith((ref) async => testCars),
        retailRepositoryProvider.overrideWithValue(repo),
        welcomeOnFirstLaunchProvider.overrideWithValue(false),
      ],
      child: Consumer(builder: (context, ref, _) {
        final router = ref.watch(routerProvider);
        return MaterialApp.router(
          routerDelegate: router.routerDelegate,
          routeInformationParser: router.routeInformationParser,
          routeInformationProvider: router.routeInformationProvider,
          backButtonDispatcher: ref.watch(backButtonProvider),
          onNavigationNotification: appHandlesBack,
          scaffoldMessengerKey: appMessengerKey,
          theme: AppTheme.light(),
          locale: const Locale('en'),
          supportedLocales: L.supported,
          localizationsDelegates: const [L.delegate, GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
          builder: (context, c) => MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: true), child: c!),
        );
      }),
    );

GoRouter _router(WidgetTester t) => ProviderScope.containerOf(t.element(find.byType(Consumer).first)).read(routerProvider);

String _where(WidgetTester t) => _router(t).state.uri.toString();

/// Presses the phone's back button. True if the app stayed open.
Future<bool> _back(WidgetTester t) async {
  // ignore: invalid_use_of_protected_member
  final stayed = await t.binding.handlePopRoute();
  await settle(t);
  return stayed;
}

void main() {
  late LocalStore store;
  late MockRepo repo;
  final exits = <String>[];

  setUp(() async {
    store = await LocalStore.memory();
    repo = mockRepo(userId: 'u1', phone: '+919999999999');
    when(() => repo.profile()).thenAnswer((_) async => null);
    exits.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.pop') exits.add('pop');
      return null;
    });
  });

  test('back from a screen with nothing behind it goes to its parent; Explore has none', () {
    expect(retailBackTarget('/'), isNull);
    expect(retailBackTarget('/welcome'), isNull);
    expect(retailBackTarget('/bookings'), '/');
    expect(retailBackTarget('/map'), '/');
    expect(retailBackTarget('/assist'), '/');
    expect(retailBackTarget('/station/s1?date=2026-12-01'), '/');
    expect(retailBackTarget('/book/pay/b1'), '/');
    expect(retailBackTarget('/book/done/b1'), '/bookings');
    expect(retailBackTarget('/booking/b1'), '/bookings');
    expect(retailBackTarget('/food-orders/o1?new=1'), '/bookings');
    expect(retailBackTarget('/food/b/b1/r/r1/cart'), '/booking/b1');
    expect(retailBackTarget('/food/b/table~Table%204/r/r1/cart'), '/food/r/r1', reason: 'dine-in: back to the restaurant menu');
    expect(retailBackTarget('/food/b/takeaway/r/r1'), '/food/r/r1');
    expect(retailBackTarget('/assist/r/a1'), '/assist');
    expect(retailBackTarget('/profile/payments'), '/profile');
    expect(retailBackTarget('/support/t/x'), '/support');
    expect(retailBackTarget('/profile'), '/');
  });

  testWidgets('back on the Bookings tab goes to Explore; on Explore it asks once, then closes', (t) async {
    usePhone(t);
    await t.pumpWidget(_app(store, repo));
    await settle(t);
    await t.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Bookings')));
    await settle(t);
    expect(_where(t), '/bookings');

    expect(await _back(t), isTrue);
    expect(_where(t), '/');
    expect(t.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex, 0);
    expect(exits, isEmpty);

    expect(await _back(t), isTrue, reason: 'first press on Explore only warns');
    expect(find.text('Press back again to exit'), findsOneWidget);
    expect(exits, isEmpty);

    expect(await _back(t), isFalse, reason: 'second press closes the app');
    expect(exits, ['pop']);
  });

  testWidgets('a pushed screen pops; a screen opened on its own goes to its parent', (t) async {
    usePhone(t);
    await t.pumpWidget(_app(store, repo));
    await settle(t);
    _router(t).push('/help');
    await settle(t);
    expect(_where(t), '/help');
    await _back(t);
    expect(_where(t), '/');

    _router(t).go('/find-booking');
    await settle(t);
    expect(await _back(t), isTrue);
    expect(_where(t), '/bookings');
    expect(exits, isEmpty);
  });

  testWidgets('the open screen is saved; Explore clears it', (t) async {
    usePhone(t);
    await t.pumpWidget(_app(store, repo));
    await settle(t);
    _router(t).push('/help');
    await settle(t);
    expect(store.lastRoute(), endsWith('|/help'));
    _router(t).push('/scan');
    await settle(t);
    expect(store.lastRoute(), endsWith('|/help'), reason: 'the camera is not reopened');
    _router(t).pop();
    _router(t).pop();
    await settle(t);
    expect(store.lastRoute(), isNull);
  });

  testWidgets('after Android closes the app, it reopens on the saved screen with Explore behind it', (t) async {
    usePhone(t);
    await store.saveLastRoute('${DateTime.now().subtract(const Duration(minutes: 5)).millisecondsSinceEpoch}|/help');
    await t.pumpWidget(_app(store, repo));
    await settle(t);
    expect(_where(t), '/help');
    await _back(t);
    expect(_where(t), '/');
  });

  testWidgets('a saved tab reopens that tab; an old saved screen is ignored', (t) async {
    usePhone(t);
    await store.saveLastRoute('${DateTime.now().millisecondsSinceEpoch}|/bookings');
    await t.pumpWidget(_app(store, repo));
    await settle(t);
    expect(_where(t), '/bookings');
    await t.pumpWidget(const SizedBox());

    await store.saveLastRoute('${DateTime.now().subtract(const Duration(hours: 3)).millisecondsSinceEpoch}|/help');
    await t.pumpWidget(_app(store, repo));
    await settle(t);
    expect(_where(t), '/');
  });
}
