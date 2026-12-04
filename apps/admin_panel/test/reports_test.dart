import 'package:admin_panel/pages/reports_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';

class _Repo extends Mock implements AdminRepository {}

final _report = CustomerReport.fromJson({
  'id': 'r1',
  'reference': 'CSABCD1234',
  'kind': 'incorrect_station_info',
  'message': 'Entrance is on the side road',
  'status': 'open',
  'created_at': '2026-11-14T05:00:00Z',
  'station_id': 's1',
  'station_name': 'Banjara EV Hub',
  'station_city': 'Hyderabad',
});

void main() {
  late _Repo repo;

  setUp(() {
    repo = _Repo();
    when(() => repo.customerReports(status: any(named: 'status'))).thenAnswer((_) async => [_report]);
    when(() => repo.setCustomerReportStatus(any(), any(), note: any(named: 'note'))).thenAnswer((_) async {});
  });

  Future<void> pump(WidgetTester tester, PlatformAccess access) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [adminRepositoryProvider.overrideWithValue(repo), platformAccessProvider.overrideWith((_) async => access)],
      child: const MaterialApp(home: Scaffold(body: ReportsPage())),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('lists open reports with station, type and message; resolve asks for a note', (tester) async {
    await pump(tester, const PlatformAccess(isStaff: true, role: PlatformRole.platformAdmin));
    verify(() => repo.customerReports(status: 'open')).called(1);
    expect(find.text('Incorrect station info'), findsOneWidget);
    expect(find.text('Banjara EV Hub · Hyderabad'), findsOneWidget);
    expect(find.text('Entrance is on the side road'), findsOneWidget);

    await tester.tap(find.text('Mark resolved'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Address corrected');
    await tester.tap(find.text('Resolve'));
    await tester.pumpAndSettle();
    verify(() => repo.setCustomerReportStatus('r1', 'resolved', note: 'Address corrected')).called(1);
  });

  testWidgets('acknowledge needs no note', (tester) async {
    await pump(tester, const PlatformAccess(isStaff: true, role: PlatformRole.platformAdmin));
    await tester.tap(find.text('Acknowledge'));
    await tester.pumpAndSettle();
    verify(() => repo.setCustomerReportStatus('r1', 'acknowledged', note: null)).called(1);
  });

  testWidgets('staff without stations.manage do not see the reports', (tester) async {
    await pump(tester, const PlatformAccess(isStaff: true, role: PlatformRole.superAdmin, permissions: {PlatformPermission.usersRead}));
    expect(find.text('Entrance is on the side road'), findsNothing);
  });
}
