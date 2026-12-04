import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_models/shared_models.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';
import 'repositories/admin_repository.dart';
import 'repositories/assistance_repository.dart';
import 'repositories/auth_repository.dart';
import 'repositories/booking_repository.dart';
import 'repositories/company_repository.dart';
import 'repositories/connector_repository.dart';
import 'repositories/ev_model_repository.dart';
import 'repositories/finance_repository.dart';
import 'repositories/location_repository.dart';
import 'repositories/notification_repository.dart';
import 'repositories/onboarding_repository.dart';
import 'repositories/restaurant_repository.dart';
import 'repositories/station_repository.dart';
import 'repositories/team_repository.dart';
import 'repositories/security_repository.dart';
import 'repositories/support_repository.dart';

/// Overridden in main() once Supabase is initialised, and in tests with fakes.
final appConfigProvider = Provider<AppConfig>((ref) => AppConfig.fromEnvironment());

final supabaseClientProvider = Provider<SupabaseClient>(
  (ref) => throw UnimplementedError('supabaseClientProvider must be overridden after Supabase.initialize'),
);

/// Which app is running: 'business' or 'admin' (overridden in each app's
/// main). Sign-ins of accounts that belong to another app are refused.
final clientAppProvider = Provider<String?>((ref) => null);

final authRepositoryProvider = Provider<AuthRepository>(
  (ref) => AuthRepository(
    ref.watch(supabaseClientProvider),
    redirectUrl: ref.watch(appConfigProvider).authRedirectUrl,
    app: ref.watch(clientAppProvider),
  ),
);
final stationRepositoryProvider = Provider<StationRepository>((ref) => StationRepository(ref.watch(supabaseClientProvider)));
final onboardingRepositoryProvider =
    Provider<OnboardingRepository>((ref) => OnboardingRepository(ref.watch(supabaseClientProvider)));
final bookingRepositoryProvider = Provider<BookingRepository>((ref) => BookingRepository(ref.watch(supabaseClientProvider)));
final notificationRepositoryProvider =
    Provider<NotificationRepository>((ref) => NotificationRepository(ref.watch(supabaseClientProvider)));
final adminRepositoryProvider = Provider<AdminRepository>((ref) => AdminRepository(ref.watch(supabaseClientProvider)));
final securityRepositoryProvider = Provider<SecurityRepository>((ref) => SecurityRepository(ref.watch(supabaseClientProvider)));
final supportRepositoryProvider = Provider<SupportRepository>((ref) => SupportRepository(ref.watch(supabaseClientProvider)));
final teamRepositoryProvider = Provider<TeamRepository>((ref) => TeamRepository(ref.watch(supabaseClientProvider)));
final locationRepositoryProvider = Provider<LocationRepository>((ref) => LocationRepository(ref.watch(supabaseClientProvider)));

/// Dropdown lists. Kept for the session: they rarely change.
final locationStatesProvider = FutureProvider<List<Place>>((ref) => ref.watch(locationRepositoryProvider).states());
final locationDistrictsProvider =
    FutureProvider.family<List<Place>, int>((ref, stateId) => ref.watch(locationRepositoryProvider).districts(stateId));
final locationCitiesProvider =
    FutureProvider.family<List<Place>, int>((ref, districtId) => ref.watch(locationRepositoryProvider).cities(districtId));

final companyRepositoryProvider = Provider<CompanyRepository>((ref) => CompanyRepository(ref.watch(supabaseClientProvider)));

final connectorRepositoryProvider = Provider<ConnectorRepository>((ref) => ConnectorRepository(ref.watch(supabaseClientProvider)));

/// Active connectors in display order. Invalidate after the list changes.
final connectorTypesProvider = FutureProvider<List<ConnectorCatalogEntry>>((ref) => ref.watch(connectorRepositoryProvider).types());

final evModelRepositoryProvider = Provider<EvModelRepository>((ref) => EvModelRepository(ref.watch(supabaseClientProvider)));

/// Active cars for slot length suggestions. Invalidate after the list changes.
final evModelsProvider = FutureProvider<List<EvModel>>((ref) => ref.watch(evModelRepositoryProvider).list());

final assistanceRepositoryProvider =
    Provider<AssistanceRepository>((ref) => AssistanceRepository(ref.watch(supabaseClientProvider)));

final restaurantRepositoryProvider =
    Provider<RestaurantRepository>((ref) => RestaurantRepository(ref.watch(supabaseClientProvider)));

final financeRepositoryProvider = Provider<FinanceRepository>((ref) => FinanceRepository(ref.watch(supabaseClientProvider)));

/// The signed-in user's id, or null. Changes on sign-in, sign-out and token
/// refresh for a different user.
final sessionUserIdProvider = StreamProvider<String?>((ref) async* {
  final auth = ref.watch(authRepositoryProvider);
  yield auth.currentUser?.id;
  await for (final state in auth.changes) {
    yield state.session?.user.id;
  }
});

/// Platform role and permissions from the database. Only used to shape the
/// UI; every action is re-authorised by the backend.
final platformAccessProvider = FutureProvider<PlatformAccess>((ref) async {
  final userId = ref.watch(sessionUserIdProvider).value;
  if (userId == null) return PlatformAccess.none;
  return ref.watch(authRepositoryProvider).platformAccess();
});

/// Businesses the signed-in user belongs to, with role and station scope.
final businessAccessProvider = FutureProvider<List<BusinessAccess>>((ref) async {
  final userId = ref.watch(sessionUserIdProvider).value;
  if (userId == null) return const [];
  final auth = ref.watch(authRepositoryProvider);
  // A session from before the per-app check (e.g. an admin login): signed out.
  if (auth.app == 'business') {
    bool ok = true;
    try {
      ok = await auth.hasAppAccess();
    } catch (_) {
      // Offline: RLS still limits what the session can see.
    }
    if (!ok) {
      await auth.signOut();
      return const [];
    }
  }
  return auth.businessAccess();
});

final unreadNotificationsProvider = FutureProvider<int>((ref) async {
  final userId = ref.watch(sessionUserIdProvider).value;
  if (userId == null) return 0;
  final list = await ref.watch(notificationRepositoryProvider).list(unreadOnly: true, limit: 100);
  return list.length;
});
