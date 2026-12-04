import 'package:admin_panel/pages/attention_page.dart';
import 'package:admin_panel/shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';

Future<void> _pumpShell(WidgetTester tester, PlatformAccess access, {AttentionCounts counts = const AttentionCounts({})}) async {
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        platformAccessProvider.overrideWith((_) async => access),
        unreadNotificationsProvider.overrideWith((_) async => 0),
        attentionCountsProvider.overrideWith((_) async => counts),
      ],
      child: const MaterialApp(
        home: AdminShell(location: '/', child: Text('page body')),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('compliance reviewer sees review screens but not finance or admin management', (tester) async {
    await _pumpShell(
      tester,
      const PlatformAccess(
        isStaff: true,
        role: PlatformRole.complianceReviewer,
        permissions: {PlatformPermission.applicationsReview, PlatformPermission.businessesRead},
      ),
    );
    expect(find.text('Attention'), findsOneWidget);
    expect(find.text('Stations'), findsOneWidget);
    expect(find.text('Finance'), findsNothing);
    expect(find.text('Admins'), findsNothing);
    expect(find.text('Settings'), findsNothing);
    expect(find.text('page body'), findsOneWidget);
  });

  testWidgets('platform admin sees every section', (tester) async {
    await _pumpShell(tester, const PlatformAccess(isStaff: true, role: PlatformRole.platformAdmin));
    for (final label in ['Dashboard', 'Attention', 'Companies', 'Stations', 'Garages', 'Users', 'Support', 'Finance', 'Admins', 'Settings', 'Security']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    // Moved inside other pages.
    for (final label in ['Applications', 'Bookings', 'Roadside', 'Partner payouts', 'Car list', 'Audit log', 'Customer reports', 'Locations']) {
      expect(find.text(label), findsNothing, reason: label);
    }
    expect(find.byKey(const Key('notifications-bell')), findsOneWidget);
  });

  testWidgets('the Attention item shows how many things are waiting', (tester) async {
    await _pumpShell(
      tester,
      const PlatformAccess(isStaff: true, role: PlatformRole.platformAdmin),
      counts: const AttentionCounts({'connectors': 3, 'locations': 2, 'reports': 0, 'roadside_unassigned': 5}),
    );
    expect(find.descendant(of: find.byType(Badge), matching: find.text('5')), findsOneWidget, reason: 'roadside waiting is not counted here');
  });

  test('pages without their own menu item light up their new home', () {
    expect(menuPathFor('/applications/abc'), '/attention');
    expect(menuPathFor('/bookings?status=confirmed'), '/stations');
    expect(menuPathFor('/assistance/xyz'), '/garages');
    expect(menuPathFor('/payouts'), '/finance');
    expect(menuPathFor('/stations/s1'), '/stations/s1');
  });

  testWidgets('the menu scrolls instead of overflowing in a short window', (tester) async {
    tester.view.physicalSize = const Size(1400, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          platformAccessProvider.overrideWith((_) async => const PlatformAccess(isStaff: true, role: PlatformRole.platformAdmin)),
          unreadNotificationsProvider.overrideWith((_) async => 0),
          attentionCountsProvider.overrideWith((_) async => const AttentionCounts({})),
        ],
        child: const MaterialApp(home: AdminShell(location: '/', child: Text('page body'))),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(find.text('Security'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('Security'), findsOneWidget);
  });

  testWidgets('super admin sees the sections the database reports, including Users', (tester) async {
    await _pumpShell(
      tester,
      const PlatformAccess(
        isStaff: true,
        role: PlatformRole.superAdmin,
        permissions: {
          PlatformPermission.applicationsReview,
          PlatformPermission.businessesRead,
          PlatformPermission.bookingsReadAll,
          PlatformPermission.usersRead,
          PlatformPermission.financeRead,
          PlatformPermission.adminsManage,
        },
      ),
    );
    for (final label in ['Dashboard', 'Attention', 'Stations', 'Users', 'Finance', 'Admins']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
  });

  testWidgets('without users.read there is no Users tab', (tester) async {
    await _pumpShell(
      tester,
      const PlatformAccess(isStaff: true, role: PlatformRole.admin, permissions: {PlatformPermission.bookingsReadAll}),
    );
    expect(find.text('Users'), findsNothing);
  });

  testWidgets('a signed-in user who is not platform staff gets no navigation', (tester) async {
    await _pumpShell(tester, PlatformAccess.none);
    expect(find.byType(NavigationRail), findsNothing);
    expect(find.text('page body'), findsNothing);
    expect(find.text('Sign out'), findsOneWidget);
  });

  test('back goes from a section to the dashboard and from a detail page to its list', () {
    expect(AdminShell.backTarget('/stations'), '/');
    expect(AdminShell.backTarget('/stations?status=active'), '/');
    expect(AdminShell.backTarget('/stations/points'), '/stations');
    expect(AdminShell.backTarget('/users/abc-123'), '/users');
    expect(AdminShell.backTarget('/'), '/');
  });
}
