import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart' show RouteMemory;

import '../data/checkout/checkout.dart';
import '../data/local_store.dart';
import '../data/location_service.dart';
import '../data/models.dart';
import '../data/reminders.dart';
import '../data/retail_repository.dart';
import '../l10n/l10n.dart';
import 'search.dart';

/// Overridden in main() (and in tests).
final localStoreProvider = Provider<LocalStore>((ref) => throw UnimplementedError('localStoreProvider must be overridden'));

final retailRepositoryProvider = Provider<RetailRepository>((ref) => RetailRepository(ref.watch(supabaseClientProvider)));
final locationServiceProvider = Provider<LocationService>((ref) => const DeviceLocationService());
final checkoutProvider = Provider<PaymentCheckout>((ref) {
  final c = createPaymentCheckout();
  ref.onDispose(c.dispose);
  return c;
});

/// Development builds without Razorpay keys pay through a test sheet that
/// simulates success or failure on the local server
/// (supabase/dev/dev_payments.sql). Pass RAZORPAY_ENABLED=true to use the
/// real Razorpay checkout in development. Production always uses Razorpay.
final mockPaymentsProvider = Provider<bool>((ref) =>
    !const bool.fromEnvironment('RAZORPAY_ENABLED') && ref.watch(appConfigProvider).environment == 'development');

/// Build number of this app, compared with the server's minimum.
const appBuildNumber = int.fromEnvironment('APP_BUILD', defaultValue: 1);

/// True while the device reports a network connection. "Connected" does not
/// guarantee the backend is reachable; requests still time out gracefully.
final onlineProvider = StreamProvider<bool>((ref) async* {
  final c = Connectivity();
  bool online(List<ConnectivityResult> r) => r.any((x) => x != ConnectivityResult.none);
  try {
    yield online(await c.checkConnectivity());
  } catch (_) {
    yield true;
  }
  yield* c.onConnectivityChanged.map(online);
});

/// The signed-in customer's id, or null for a guest.
final customerIdProvider = StreamProvider<String?>((ref) async* {
  final repo = ref.watch(retailRepositoryProvider);
  // A session from before the customer-only rule (e.g. an admin login):
  // signed out. Offline: kept; RLS still limits what it can see.
  if (repo.userId != null) {
    var ok = true;
    try {
      ok = await repo.hasCustomerAccess();
    } catch (_) {}
    if (!ok) await repo.signOut();
  }
  yield repo.userId;
  await for (final s in repo.authChanges) {
    yield s.session?.user.id;
  }
});

/// Explore starts Near Me by itself on first open (charger question, then
/// location). Off in widget tests, which drive the screen by hand.
final autoNearMeProvider = Provider<bool>((ref) => true);

/// Ask about the car and battery when a station opens, to suggest a slot
/// length. Widget tests that aren't about it turn it off.
final askChargeNeedsProvider = Provider<bool>((ref) => true);

final profileProvider = FutureProvider<CustomerProfile?>((ref) async {
  final id = ref.watch(customerIdProvider).value;
  if (id == null) return null;
  final repo = ref.watch(retailRepositoryProvider);
  final p = await repo.profile();
  // On this device, a number known to be opted in skips the WhatsApp checkbox.
  final phone = repo.sessionPhone ?? p?.phone;
  if (p != null && phone != null) await ref.read(localStoreProvider).rememberWhatsAppOptIn(phone, p.whatsappOptIn);
  return p;
});

final termsProvider = FutureProvider<BookingTerms>((ref) => ref.watch(retailRepositoryProvider).terms());

/// Whether the signed-in customer accepted the current booking terms. False
/// for a guest.
final termsAcceptedProvider = FutureProvider<bool>((ref) async {
  final id = ref.watch(customerIdProvider).value;
  if (id == null) return false;
  final terms = await ref.watch(termsProvider.future);
  return ref.watch(retailRepositoryProvider).hasAcceptedTerms(terms.termsVersion);
});

final stationProvider = FutureProvider.autoDispose.family<StationDetail, String>((ref, id) {
  // Distance is measured from the search centre (or the start of the trip),
  // read once.
  final anchor = ref.read(searchProvider).anchor;
  return ref.watch(retailRepositoryProvider).station(id, lat: anchor?.latitude, lng: anchor?.longitude);
});

typedef SlotQuery = ({String stationId, DateTime date});
final slotsProvider = FutureProvider.autoDispose.family<SlotGrid, SlotQuery>(
  (ref, q) => ref.watch(retailRepositoryProvider).slots(q.stationId, q.date),
);

final myBookingsProvider = FutureProvider<List<CustomerBooking>>((ref) async {
  final id = ref.watch(customerIdProvider).value;
  if (id == null) return const [];
  return ref.watch(retailRepositoryProvider).myBookings();
});

final bookingProvider = FutureProvider.autoDispose.family<CustomerBooking, String>(
  (ref, id) => ref.watch(retailRepositoryProvider).booking(id),
);

/// The earliest upcoming confirmed or pending booking, for the home screen.
final nextBookingProvider = Provider<CustomerBooking?>((ref) {
  final list = ref.watch(myBookingsProvider).value ?? const [];
  final now = DateTime.now();
  final upcoming = list.where((b) => b.isUpcomingAt(now)).toList()..sort((a, b) => a.startAt.compareTo(b.startAt));
  return upcoming.isEmpty ? null : upcoming.first;
});

final recentStationsProvider = NotifierProvider<RecentStationsController, List<RecentStation>>(RecentStationsController.new);

class RecentStationsController extends Notifier<List<RecentStation>> {
  @override
  List<RecentStation> build() => ref.watch(localStoreProvider).recentStations();

  Future<void> add(StationSummary s) async {
    await ref.read(localStoreProvider).addRecentStation(RecentStation(id: s.id, name: s.name, subtitle: s.shortAddress, viewedAt: DateTime.now()));
    state = ref.read(localStoreProvider).recentStations();
  }

  Future<void> clear() async {
    await ref.read(localStoreProvider).clearRecent();
    state = const [];
  }
}

/// Phone notifications for bookings; overridden in main() on Android/iOS.
final reminderSchedulerProvider = Provider<ReminderScheduler>((ref) => ReminderScheduler.none);

final remindersEnabledProvider = NotifierProvider<RemindersEnabledController, bool>(RemindersEnabledController.new);

class RemindersEnabledController extends Notifier<bool> {
  @override
  bool build() => ref.watch(localStoreProvider).remindersEnabled();

  Future<void> set(bool on) async {
    state = on;
    await ref.read(localStoreProvider).setRemindersEnabled(on);
  }
}

/// Keeps the phone's scheduled reminders in step with the customer's
/// bookings (new, moved, cancelled) and language. Watched by the app root.
final reminderSyncProvider = Provider<void>((ref) {
  final scheduler = ref.watch(reminderSchedulerProvider);
  final enabled = ref.watch(remindersEnabledProvider);
  final signedIn = ref.watch(customerIdProvider).value != null;
  final bookings = ref.watch(myBookingsProvider).value;
  final locale = ref.watch(localeProvider);
  if (!enabled || !signedIn) {
    scheduler.replaceAll(const []);
    return;
  }
  if (bookings == null) return;
  final l = L(locale, L.stringsFor(locale.languageCode));
  scheduler.replaceAll(planReminders(bookings, l, DateTime.now()));
});

final myWaitlistProvider = FutureProvider<List<WaitlistEntry>>((ref) async {
  final id = ref.watch(customerIdProvider).value;
  if (id == null) return const [];
  return ref.watch(retailRepositoryProvider).myWaitlist();
});

final stationReviewsProvider = FutureProvider.autoDispose.family<StationReviews, String>(
  (ref, id) => ref.watch(retailRepositoryProvider).stationReviews(id),
);

final vehicleProvider = NotifierProvider<VehicleController, VehicleProfile?>(VehicleController.new);

class VehicleController extends Notifier<VehicleProfile?> {
  @override
  VehicleProfile? build() => ref.watch(localStoreProvider).vehicle();

  Future<void> set(VehicleProfile? v) async {
    state = v;
    await ref.read(localStoreProvider).setVehicle(v);
  }
}

/// Explore's Advance switch. On: pre-booking (station, connector, a time,
/// pay). Off: walk-in (station, connector, how much to charge, pay, charge
/// now). Remembered on the device.
final advanceBookingProvider = NotifierProvider<AdvanceBookingController, bool>(AdvanceBookingController.new);

class AdvanceBookingController extends Notifier<bool> {
  @override
  bool build() => ref.watch(localStoreProvider).advanceBooking();

  Future<void> set(bool on) async {
    state = on;
    await ref.read(localStoreProvider).setAdvanceBooking(on);
  }
}

final myConnectorProvider = NotifierProvider<MyConnectorController, ConnectorType?>(MyConnectorController.new);

/// The connector remembered under My vehicle, preselected when searching.
class MyConnectorController extends Notifier<ConnectorType?> {
  @override
  ConnectorType? build() {
    final wire = ref.watch(localStoreProvider).myConnector();
    return wire == null ? null : ConnectorType.parse(wire);
  }

  Future<void> set(ConnectorType? c) async {
    state = c;
    await ref.read(localStoreProvider).setMyConnector(c?.wire);
  }
}

final favouriteStationsProvider = NotifierProvider<FavouriteStationsController, List<RecentStation>>(FavouriteStationsController.new);

/// Starred stations, kept on this device.
class FavouriteStationsController extends Notifier<List<RecentStation>> {
  @override
  List<RecentStation> build() => ref.watch(localStoreProvider).favouriteStations();

  bool contains(String id) => state.any((s) => s.id == id);

  /// Adds or removes [s]; returns true when it is now a favourite.
  Future<bool> toggle(StationSummary s) async {
    final adding = !contains(s.id);
    final list = adding
        ? [RecentStation(id: s.id, name: s.name, subtitle: s.shortAddress, viewedAt: DateTime.now()), ...state]
        : state.where((r) => r.id != s.id).toList();
    state = list;
    await ref.read(localStoreProvider).setFavouriteStations(list);
    return adding;
  }
}

/// Theme and text size chosen in Profile.
@immutable
class Appearance {
  const Appearance({this.themeMode = ThemeMode.light, this.textScale = 1.0});
  final ThemeMode themeMode;
  final double textScale;
}

final appearanceProvider = NotifierProvider<AppearanceController, Appearance>(AppearanceController.new);

class AppearanceController extends Notifier<Appearance> {
  static const textScales = [1.0, 1.15, 1.3];

  @override
  Appearance build() {
    final store = ref.watch(localStoreProvider);
    final mode = ThemeMode.values.where((m) => m.name == store.themeMode()).firstOrNull ?? ThemeMode.light;
    final scale = store.textScale();
    return Appearance(themeMode: mode, textScale: textScales.contains(scale) ? scale : 1.0);
  }

  Future<void> setThemeMode(ThemeMode m) async {
    state = Appearance(themeMode: m, textScale: state.textScale);
    await ref.read(localStoreProvider).setThemeMode(m.name);
  }

  Future<void> setTextScale(double v) async {
    state = Appearance(themeMode: state.themeMode, textScale: v);
    await ref.read(localStoreProvider).setTextScale(v);
  }
}

final localeProvider = NotifierProvider<LocaleController, Locale>(LocaleController.new);

class LocaleController extends Notifier<Locale> {
  static const supported = [Locale('en'), Locale('te')];

  @override
  Locale build() {
    final saved = ref.watch(localStoreProvider).locale();
    if (saved != null) return Locale(saved);
    final device = WidgetsBinding.instance.platformDispatcher.locale.languageCode;
    return supported.any((l) => l.languageCode == device) ? Locale(device) : const Locale('en');
  }

  Future<void> set(Locale l) async {
    state = l;
    await ref.read(localStoreProvider).setLocale(l.languageCode);
    if (ref.read(customerIdProvider).value != null) {
      unawaited(ref.read(retailRepositoryProvider).updateProfile(locale: '${l.languageCode}-IN').catchError((_) {}));
    }
  }
}

/// Converts any error into something the UI can explain.
AppFailure failureOf(Object e) => AppFailure.from(e);

/// Remembers the open screen so the app reopens on it after Android closes
/// it in the background.
final routeMemoryProvider = Provider<RouteMemory>((ref) {
  final store = ref.read(localStoreProvider);
  final m = RouteMemory(read: store.lastRoute, write: store.saveLastRoute)..watchLifecycle();
  ref.onDispose(m.dispose);
  return m;
});
