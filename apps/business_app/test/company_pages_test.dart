import 'package:business_app/pages/company/company_pages.dart';
import 'package:business_app/pages/company/company_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';

class _MockCompanies extends Mock implements CompanyRepository {}

const _company = Company(
  id: 'c1',
  brandName: 'GoEV',
  legalName: 'GoEV Mobility Pvt Ltd',
  ownerFullName: 'Ravi Kumar',
  contactPhone: '+919876543210',
  contactEmail: 'ravi@goev.in',
  status: CompanyStatus.active,
  franchiseCount: 2,
  pendingRequests: 1,
);

final _report = CompanyReport.fromJson({
  'totals': {
    'bookings': 42, 'completed': 30, 'upcoming': 5, 'cancelled': 4, 'no_show': 3, 'customers': 25,
    'revenue_paise': 1250000, 'kwh': 625.5, 'prepaid_bookings': 30, 'franchises': 2, 'active_stations': 3,
  },
  'daily': [
    {'date': '2026-11-26', 'bookings': 10, 'revenue_paise': 300000, 'kwh': 150},
  ],
  'by_franchise': [
    {'business_id': 'b1', 'business_name': 'GoEV Vijayawada', 'city': 'Vijayawada', 'stations': 2, 'bookings': 30, 'completed': 22,
     'cancelled': 2, 'no_show': 1, 'revenue_paise': 900000, 'kwh': 450},
    {'business_id': 'b2', 'business_name': 'GoEV Guntur', 'city': 'Guntur', 'stations': 1, 'bookings': 12, 'completed': 8,
     'cancelled': 2, 'no_show': 2, 'revenue_paise': 350000, 'kwh': 175.5},
  ],
  'by_station': <Object>[],
  'notes': ['Revenue and units count prepaid charging paid in the ChargeKaro app.'],
});

Widget _app(CompanyRepository repo, Widget home) {
  final router = GoRouter(routes: [
    GoRoute(path: '/', builder: (_, _) => home),
    GoRoute(path: '/company/franchise/:id', builder: (_, s) => Text('franchise ${s.pathParameters['id']}')),
  ]);
  return ProviderScope(
    overrides: [
      companyRepositoryProvider.overrideWithValue(repo),
      myCompanyProvider.overrideWith((ref) async => _company),
      businessAccessProvider.overrideWith((ref) async => const <BusinessAccess>[]),
    ],
    child: MaterialApp.router(
      routerConfig: router,
      builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: true), child: child!),
    ),
  );
}

void main() {
  late _MockCompanies repo;
  setUpAll(() => registerFallbackValue(DateTime(2026)));
  setUp(() {
    repo = _MockCompanies();
    when(() => repo.report(any(), any(), any(), businessId: any(named: 'businessId'), stationId: any(named: 'stationId')))
        .thenAnswer((_) async => _report);
    when(() => repo.franchises(any())).thenAnswer((_) async => [
          Franchise.fromJson({
            'business_id': 'b1', 'business_name': 'GoEV Vijayawada', 'owner_full_name': 'Lakshmi', 'contact_phone': '+919000000001',
            'contact_email': 'lakshmi@test.in', 'business_status': 'active', 'city': 'Vijayawada', 'stations': <Object>[],
          }),
        ]);
    when(() => repo.requests(any())).thenAnswer((_) async => [
          CompanyLinkRequest.fromJson({'id': 'r1', 'invited_email': 'suresh@test.in', 'status': 'pending', 'created_at': '2026-11-27T10:00:00Z'}),
        ]);
    when(() => repo.requestLink(any(), any(), message: any(named: 'message'))).thenAnswer((_) async {});
  });

  testWidgets('dashboard shows brand totals and franchises ranked by revenue', (tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(repo, const CompanyHomePage()));
    await tester.pumpAndSettle();

    expect(find.text('GoEV'), findsOneWidget);
    expect(find.text('₹12,500.00'), findsOneWidget);
    expect(find.text('625.5 kWh'), findsOneWidget);
    expect(find.text('42'), findsOneWidget);
    expect(find.text('GoEV Vijayawada'), findsOneWidget);
    expect(find.text('₹9,000.00'), findsOneWidget);

    await tester.ensureVisible(find.text('GoEV Guntur'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('GoEV Guntur'));
    await tester.pumpAndSettle();
    expect(find.text('franchise b2'), findsOneWidget);
  });

  testWidgets('changing the date range reloads the report', (tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(repo, const CompanyHomePage()));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('range-today')));
    await tester.pumpAndSettle();
    final today = istToday();
    verify(() => repo.report('c1', today, today, businessId: null, stationId: null)).called(1);
  });

  testWidgets('franchises tab lists franchises and sends a join request by email', (tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(repo, const CompanyHomePage()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Franchises').last);
    await tester.pumpAndSettle();

    expect(find.text('GoEV Vijayawada'), findsWidgets);
    expect(find.text('suresh@test.in'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('add-franchise')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('franchise-email')), 'new.owner@test.in');
    await tester.tap(find.byKey(const ValueKey('franchise-send')));
    await tester.pumpAndSettle();
    verify(() => repo.requestLink('c1', 'new.owner@test.in', message: '')).called(1);
  });

  testWidgets('franchise owner accepts a brand request after confirming', (tester) async {
    when(() => repo.myLinks()).thenAnswer((_) async => MyCompanyLinks.fromJson({
          'requests': [
            {'id': 'r9', 'business_id': 'b1', 'business_name': 'Lakshmi EV', 'company_id': 'c1', 'brand_name': 'GoEV',
             'legal_name': 'GoEV Mobility Pvt Ltd', 'contact_phone': '+919876543210', 'contact_email': 'ravi@goev.in',
             'message': 'Welcome', 'created_at': '2026-11-27T10:00:00Z'},
          ],
          'links': <Object>[],
        }));
    when(() => repo.respond(any(), accept: any(named: 'accept'))).thenAnswer((_) async {});
    await tester.pumpWidget(_app(repo, const BrandLinkPage()));
    await tester.pumpAndSettle();
    expect(find.text('GoEV wants to add Lakshmi EV as a franchise'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('brand-accept-r9')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Accept').last);
    await tester.pumpAndSettle();
    verify(() => repo.respond('r9', accept: true)).called(1);
  });

  test('date presets', () {
    final now = DateTime.utc(2026, 11, 27, 6);
    expect(periodFor(CompanyRange.week, now: now).from, DateTime(2026, 11, 21));
    expect(periodFor(CompanyRange.thisMonth, now: now).from, DateTime(2026, 11, 1));
    final last = periodFor(CompanyRange.lastMonth, now: now);
    expect(last.from, DateTime(2026, 10, 1));
    expect(last.to, DateTime(2026, 10, 31));
  });
}
