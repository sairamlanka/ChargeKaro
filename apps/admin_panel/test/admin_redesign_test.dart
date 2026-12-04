import 'package:admin_panel/pages/attention_page.dart';
import 'package:admin_panel/pages/settings_page.dart';
import 'package:admin_panel/pages/staff_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';

class _Admin extends Mock implements AdminRepository {}

/// Phone screen, where the admin panel is used most.
void _phone(WidgetTester t, {double height = 1600}) {
  t.view.physicalSize = Size(390, height);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
}

PlatformAccess _access(Set<String> permissions, {PlatformRole role = PlatformRole.admin}) =>
    PlatformAccess(isStaff: true, role: role, permissions: permissions);

void main() {
  late _Admin admin;

  setUp(() {
    admin = _Admin();
  });

  group('Attention', () {
    testWidgets('shows every waiting list as a tile with its count and opens the first one waiting', (t) async {
      _phone(t);
      when(() => admin.customerReports(status: any(named: 'status'))).thenAnswer((_) async => []);
      await t.pumpWidget(ProviderScope(
        overrides: [
          adminRepositoryProvider.overrideWithValue(admin),
          platformAccessProvider.overrideWith((_) async => _access({PlatformPermission.stationsManage, PlatformPermission.locationsManage})),
          attentionCountsProvider.overrideWith((_) async => const AttentionCounts({'locations': 0, 'reports': 2})),
        ],
        child: const MaterialApp(home: Scaffold(body: AttentionPage())),
      ));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.byKey(const ValueKey('attention-tab-locations')), findsOneWidget);
      expect(find.byKey(const ValueKey('attention-tab-reports')), findsOneWidget);
      expect(find.byKey(const ValueKey('attention-tab-connectors')), findsNothing, reason: 'no permission');
      expect(find.text('2'), findsOneWidget);
      // Customer reports opened because it has something waiting.
      expect(find.text('No reports'), findsOneWidget);
      verify(() => admin.customerReports(status: 'open')).called(1);
    });
  });

  group('Settings', () {
    final settings = <Map<String, dynamic>>[
      {'key': 'booking_fee_paise', 'value': 1200, 'description': 'fee'},
      {'key': 'payment_hold_minutes', 'value': 10, 'description': 'hold'},
      {'key': 'nearby_radius_km', 'value': 5, 'description': 'near'},
      {'key': 'currency', 'value': 'INR', 'description': 'cur'},
      {'key': 'support', 'value': {'accept_sla_minutes': 15, 'reopen_days': 7}, 'description': 'support'},
      {'key': 'checkin_settings', 'value': {'late_window_basis': 'start', 'clock_skew_minutes': 5}, 'description': 'checkin'},
      {'key': 'assistance_radii_km', 'value': [5, 10, 15], 'description': 'radii'},
      {'key': 'mystery_flag', 'value': {'a': 1}, 'description': 'Something new'},
    ];

    Future<void> pump(WidgetTester t) async {
      // Tall enough that every group is built.
      _phone(t, height: 4000);
      when(() => admin.settings()).thenAnswer((_) async => settings);
      when(() => admin.updateSetting(any(), any(), any())).thenAnswer((_) async {});
      await t.pumpWidget(ProviderScope(
        overrides: [
          adminRepositoryProvider.overrideWithValue(admin),
          platformAccessProvider.overrideWith((_) async => _access({PlatformPermission.settingsManage})),
        ],
        child: const MaterialApp(home: Scaffold(body: SettingsPage())),
      ));
      await t.pumpAndSettle();
    }

    testWidgets('groups rules with plain names and values, no raw JSON', (t) async {
      await pump(t);
      expect(t.takeException(), isNull);
      expect(find.text('BOOKING & PAYMENT'), findsOneWidget);
      expect(find.text('Booking fee'), findsOneWidget);
      expect(find.text('₹12.00'), findsOneWidget);
      expect(find.text('10 min'), findsOneWidget);
      expect(find.text('5 km'), findsOneWidget);
      expect(find.text('Slot start'), findsOneWidget);
      expect(find.text('5 → 10 → 15 km'), findsOneWidget);
      expect(find.text('INR'), findsOneWidget);
      expect(find.textContaining('{'), findsNothing);
      expect(find.text('OTHER SETTINGS'), findsOneWidget, reason: 'unknown keys still editable');
    });

    testWidgets('editing one field inside a group saves the whole setting with a reason', (t) async {
      await pump(t);
      await t.tap(find.text('Escalate a ticket after'));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('setting-value')), '20');
      await t.enterText(find.byKey(const Key('setting-reason')), 'Team is small');
      await t.pump();
      await t.tap(find.byKey(const Key('setting-save')));
      await t.pumpAndSettle();
      verify(() => admin.updateSetting('support', {'accept_sla_minutes': 20, 'reopen_days': 7}, 'Team is small')).called(1);
    });

    testWidgets('a simple value saves as a number', (t) async {
      await pump(t);
      await t.tap(find.text('Payment wait time'));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('setting-value')), '15');
      await t.enterText(find.byKey(const Key('setting-reason')), 'Slow UPI apps');
      await t.pump();
      await t.tap(find.byKey(const Key('setting-save')));
      await t.pumpAndSettle();
      verify(() => admin.updateSetting('payment_hold_minutes', 15, 'Slow UPI apps')).called(1);
    });
  });

  group('Admins', () {
    testWidgets('each admin shows name, email, role and extra access in plain words', (t) async {
      _phone(t);
      when(() => admin.staff()).thenAnswer((_) async => [
            StaffMember.fromJson({
              'user_id': 'me', 'role': 'platform_admin', 'is_active': true,
              'profiles': {'full_name': 'Sai', 'email': 'sai@example.com'},
            }),
            StaffMember.fromJson({
              'user_id': 'u2', 'role': 'admin', 'is_active': true,
              'profiles': {'full_name': 'Omkar Ops', 'email': 'ops@chargekaro.local'},
              'platform_staff_permission_overrides': [
                {'permission': 'finance.read', 'granted': true},
                {'permission': 'finance.expenses.write', 'granted': true},
              ],
            }),
          ]);
      when(() => admin.permissions()).thenAnswer((_) async => []);
      await t.pumpWidget(ProviderScope(
        overrides: [
          adminRepositoryProvider.overrideWithValue(admin),
          sessionUserIdProvider.overrideWith((_) => Stream.value('me')),
          platformAccessProvider.overrideWith((_) async => _access({PlatformPermission.adminsManage}, role: PlatformRole.platformAdmin)),
        ],
        child: const MaterialApp(home: Scaffold(body: StaffPage())),
      ));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.text('Sai (you)'), findsOneWidget);
      expect(find.text('Omkar Ops'), findsOneWidget);
      expect(find.text('ops@chargekaro.local'), findsOneWidget);
      expect(find.text('See finance'), findsOneWidget);
      expect(find.text('Add expenses'), findsOneWidget);
      expect(find.textContaining('finance.read'), findsNothing);
      expect(find.byKey(const ValueKey('edit-access-u2')), findsOneWidget);
      expect(find.byKey(const ValueKey('remove-u2')), findsOneWidget);
      expect(find.byKey(const ValueKey('remove-me')), findsNothing, reason: 'cannot remove yourself');
    });
  });
}
