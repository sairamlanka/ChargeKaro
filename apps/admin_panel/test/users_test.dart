import 'package:admin_panel/export/csv.dart';
import 'package:admin_panel/pages/users_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';

class _Repo extends Mock implements AdminRepository {}

final _customer = AdminUserRow.fromJson({
  'kind': 'retail',
  'user_id': 'u1',
  'full_name': 'Asha Rao',
  'phone': '+919800000001',
  'email': 'asha@example.com',
  'created_at': '2026-10-01T05:00:00Z',
  'bookings_total': 3,
  'bookings_completed': 2,
  'last_booking_at': '2026-11-01T05:00:00Z',
  'assistance_total': 0,
  'deletion_request': null,
});

final _staff = AdminUserRow.fromJson({
  'kind': 'station',
  'user_id': 'u2',
  'member_id': 'm2',
  'full_name': 'Ravi Kumar',
  'phone': '+919800000002',
  'email': 'ravi@example.com',
  'created_at': '2026-10-01T05:00:00Z',
  'role': 'station_staff',
  'member_status': 'active',
  'member_since': '2026-10-05T05:00:00Z',
  'business_id': 'b1',
  'business_name': 'Green Charge',
  'business_status': 'active',
  'capabilities': ['charging'],
  'station_count': 2,
  'garage_count': 0,
});

void main() {
  late _Repo repo;

  setUpAll(() => registerFallbackValue(UserKind.retail));

  setUp(() {
    repo = _Repo();
    when(() => repo.userCounts()).thenAnswer((_) async => const AdminUserCounts(retail: 1, station: 1, garage: 0, deletionPending: 1));
    when(() => repo.deletionRequests()).thenAnswer(
      (_) async => [
        DeletionRequest.fromJson({
          'id': 'd1',
          'user_id': 'u1',
          'status': 'pending',
          'reason': 'Not using it',
          'created_at': '2026-11-05T05:00:00Z',
          'full_name': 'Asha Rao',
          'active_bookings': 0,
        }),
      ],
    );
    when(
      () => repo.users(
        UserKind.retail,
        search: any(named: 'search'),
        limit: any(named: 'limit'),
        offset: any(named: 'offset'),
      ),
    ).thenAnswer((_) async => AdminUserPage(total: 1, rows: [_customer]));
    when(
      () => repo.users(
        UserKind.station,
        search: any(named: 'search'),
        limit: any(named: 'limit'),
        offset: any(named: 'offset'),
      ),
    ).thenAnswer((_) async => AdminUserPage(total: 1, rows: [_staff]));
    when(
      () => repo.users(
        UserKind.garage,
        search: any(named: 'search'),
        limit: any(named: 'limit'),
        offset: any(named: 'offset'),
      ),
    ).thenAnswer((_) async => const AdminUserPage(total: 0, rows: []));
  });

  Future<void> pump(WidgetTester tester, PlatformAccess access) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [adminRepositoryProvider.overrideWithValue(repo), platformAccessProvider.overrideWith((_) async => access)],
        child: const MaterialApp(home: Scaffold(body: UsersPage())),
      ),
    );
    await tester.pumpAndSettle();
  }

  const superAdmin = PlatformAccess(isStaff: true, role: PlatformRole.superAdmin, permissions: {PlatformPermission.usersRead});
  const platformAdmin = PlatformAccess(isStaff: true, role: PlatformRole.platformAdmin);

  testWidgets('three tabs with counts; retailer tab lists customers and deletion requests', (tester) async {
    await pump(tester, platformAdmin);
    expect(find.text('Retailer (1)'), findsOneWidget);
    expect(find.text('Power station (1)'), findsOneWidget);
    expect(find.text('Garage (0)'), findsOneWidget);
    expect(find.text('Asha Rao'), findsWidgets);
    expect(find.text('Account deletion requests (1)'), findsOneWidget);
    expect(find.byTooltip('Approve deletion'), findsOneWidget);
    await tester.tap(find.text('Power station (1)'));
    await tester.pumpAndSettle();
    expect(find.text('Ravi Kumar'), findsOneWidget);
    expect(find.text('Station staff'), findsOneWidget);
  });

  testWidgets('super admin is read-only: no export, no deletion decisions', (tester) async {
    await pump(tester, superAdmin);
    expect(find.textContaining('read-only access'), findsOneWidget);
    final export = tester.widget<OutlinedButton>(find.ancestor(of: find.text('Export CSV'), matching: find.byType(OutlinedButton)));
    expect(export.onPressed, isNull);
    expect(find.byTooltip('Approve deletion'), findsNothing);
  });

  testWidgets('platform admin can export', (tester) async {
    await pump(tester, platformAdmin);
    expect(find.textContaining('read-only access'), findsNothing);
    final export = tester.widget<OutlinedButton>(find.ancestor(of: find.text('Export CSV'), matching: find.byType(OutlinedButton)));
    expect(export.onPressed, isNotNull);
  });

  test('users CSV has one row per user and neutralises formulas', () {
    final evil = AdminUserRow.fromJson({
      'kind': 'retail',
      'user_id': 'u3',
      'full_name': '=HYPERLINK("x")',
      'created_at': '2026-10-01T05:00:00Z',
    });
    final csv = usersCsv(UserKind.retail, [_customer, evil]).split('\r\n');
    expect(csv, hasLength(3));
    expect(csv[1], startsWith("Asha Rao,'+919800000001,asha@example.com,2026-10-01,3,2,2026-11-01"), reason: 'a leading + is kept as text');
    expect(csv[2], startsWith('"\'=HYPERLINK(""x"")"'));
    final team = usersCsv(UserKind.station, [_staff]).split('\r\n');
    expect(team[1], contains('Station staff,Active,Green Charge,Active,2,0'));
  });
}
