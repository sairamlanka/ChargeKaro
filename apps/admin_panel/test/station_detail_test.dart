import 'package:admin_panel/export/qr_stickers.dart';
import 'package:admin_panel/pages/station_detail_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';

class _Repo extends Mock implements StationRepository {}

class _Bookings extends Mock implements BookingRepository {}

final _station = Station.fromJson({
  'id': 's1', 'business_id': 'b1', 'name': 'Demo EV Hub', 'description': 'Next to the mall',
  'address_line1': '12 MG Road', 'city': 'Vijayawada', 'district': 'NTR', 'state': 'Andhra Pradesh', 'postal_code': '520010',
  'latitude': 16.5, 'longitude': 80.6, 'contact_phone': '+919999999999', 'parking_spaces': 6,
  'amenities': ['restroom', 'cafe'], 'accepted_payment_methods': ['upi'], 'status': 'active', 'created_at': '2026-11-01T00:00:00Z',
});

final _business = Business.fromJson({
  'id': 'b1', 'owner_id': 'u1', 'legal_name': 'Demo EV Pvt Ltd', 'display_name': 'Demo EV', 'owner_full_name': 'Owner',
  'contact_phone': '+919999999999', 'contact_email': 'owner@demo-ev.local', 'status': 'approved', 'is_demo': true,
  'created_at': '2026-11-01T00:00:00Z',
});

ChargingPoint _point(String id, String code, {int? price, required List<Map<String, Object?>> connectors}) => ChargingPoint.fromJson({
      'id': id, 'station_id': 's1', 'code': code, 'current_type': 'dc', 'max_power_kw': 60, 'vehicle_compatibility': ['four_wheeler'],
      'operational_status': 'available', 'status_source': 'manual', 'status_updated_at': '2026-11-23T10:00:00Z',
      'price_per_kwh_paise': price, 'charging_connectors': connectors,
    });

void main() {
  late _Repo repo;

  setUp(() {
    repo = _Repo();
    when(() => repo.station('s1')).thenAnswer((_) async => _station);
    when(() => repo.business('b1')).thenAnswer((_) async => _business);
    when(() => repo.points('s1')).thenAnswer((_) async => [
          _point('p1', 'DC-1', price: 1800, connectors: [
            {'id': 'c1', 'connector_number': 1, 'connector_type': 'ccs2', 'advance_booking': true},
            {'id': 'c2', 'connector_number': 2, 'connector_type': 'chademo', 'max_power_kw': 50, 'advance_booking': false},
          ]),
          _point('p2', 'DC-2', connectors: [
            {'id': 'c3', 'connector_number': 1, 'connector_type': 'ccs2', 'advance_booking': false},
          ]),
        ]);
    when(() => repo.hours('s1')).thenAnswer((_) async => const [OperatingHours(dayOfWeek: 1, opensMinute: 360, closesMinute: 1320)]);
    when(() => repo.policy('s1')).thenAnswer((_) async => BookingPolicy.fromJson({
          'station_id': 's1', 'slot_duration_minutes': 30, 'min_booking_minutes': 30, 'max_booking_minutes': 120,
          'min_advance_minutes': 15, 'max_advance_days': 7, 'buffer_minutes': 5, 'arrival_grace_minutes': 10,
          'early_checkin_minutes': 10, 'customer_cancel_until_minutes': 0, 'auto_no_show_enabled': true,
        }));
    when(() => repo.blockedPeriods('s1')).thenAnswer((_) async => const []);
    when(() => repo.photos('s1')).thenAnswer((_) async => [<String, dynamic>{'id': 'ph1'}]);
  });

  testWidgets('shows energy price, connectors with Advance / walk-in, hours and rules', (t) async {
    t.view.physicalSize = const Size(1400, 1800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(ProviderScope(
      overrides: [stationRepositoryProvider.overrideWithValue(repo)],
      child: const MaterialApp(home: Scaffold(body: StationDetailPage(id: 's1'))),
    ));
    await t.pumpAndSettle();

    expect(find.text('Demo EV Hub'), findsWidgets);
    expect(find.text('Next to the mall'), findsOneWidget);
    expect(find.textContaining('per kWh'), findsOneWidget);
    expect(find.textContaining('Not set'), findsOneWidget);
    expect(find.text('#1 CCS2 · 60 kW · Advance + walk-in'), findsOneWidget);
    expect(find.textContaining('· 50 kW · Walk-in only'), findsOneWidget);
    expect(find.textContaining('Walk-in only'), findsNWidgets(2));
    expect(find.text('Mon 06:00–22:00'), findsOneWidget);
    expect(find.text('30 min'), findsWidgets);
    expect(find.text('7 days ahead'), findsOneWidget);
  });

  testWidgets('admins who can see bookings get a Bookings tab with only this station', (t) async {
    t.view.physicalSize = const Size(390, 1400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final bookings = _Bookings();
    when(() => bookings.search(
          stationId: any(named: 'stationId'),
          reference: any(named: 'reference'),
          status: any(named: 'status'),
          paymentStatus: any(named: 'paymentStatus'),
          checkin: any(named: 'checkin'),
          from: any(named: 'from'),
          to: any(named: 'to'),
          limit: any(named: 'limit'),
        )).thenAnswer((_) async => []);
    when(() => bookings.checkinStats(
          stationId: any(named: 'stationId'),
          status: any(named: 'status'),
          paymentStatus: any(named: 'paymentStatus'),
          from: any(named: 'from'),
          to: any(named: 'to'),
        )).thenAnswer((_) async => CheckinStats.fromJson({'checked_in': 0, 'not_checked_in': 0}));
    await t.pumpWidget(ProviderScope(
      overrides: [
        stationRepositoryProvider.overrideWithValue(repo),
        bookingRepositoryProvider.overrideWithValue(bookings),
        platformAccessProvider.overrideWith(
            (_) async => const PlatformAccess(isStaff: true, role: PlatformRole.admin, permissions: {PlatformPermission.bookingsReadAll})),
      ],
      child: const MaterialApp(home: Scaffold(body: StationDetailPage(id: 's1'))),
    ));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('station-tab-bookings')));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(find.text('No bookings found'), findsOneWidget);
    verify(() => bookings.search(
          stationId: 's1',
          reference: any(named: 'reference'),
          status: any(named: 'status'),
          paymentStatus: any(named: 'paymentStatus'),
          checkin: any(named: 'checkin'),
          from: any(named: 'from'),
          to: any(named: 'to'),
          limit: any(named: 'limit'),
        )).called(greaterThan(0));
  });

  testWidgets('Print QR stickers: one for the station and one per charger, printable sheet', (t) async {
    t.view.physicalSize = const Size(1400, 1800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final asked = <String>[];
    String? html;
    await t.pumpWidget(ProviderScope(
      overrides: [
        stationRepositoryProvider.overrideWithValue(repo),
        placeQrFetcherProvider.overrideWithValue((kind, id) async {
          asked.add('$kind:$id');
          final code = '${id}aaaaaaaaaaaaaa'.substring(0, 14);
          return (code: code, url: 'https://chargekaro.in/q/$code');
        }),
        stickerSheetOpenerProvider.overrideWithValue((name, h) async {
          html = h;
          return 'opened';
        }),
      ],
      child: const MaterialApp(home: Scaffold(body: StationDetailPage(id: 's1'))),
    ));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('print-qr')));
    await t.pumpAndSettle();
    expect(asked, ['station:s1', 'charger:p1', 'charger:p2']);
    expect(html, contains('Charger DC-1 · DC 60 kW'));
    expect(html, contains('<svg'));
    expect('<section class="sticker">'.allMatches(html!).length, 3);
    expect(find.text('3 stickers opened in a new tab for printing'), findsOneWidget);
  });

  test('sticker QR is a valid square SVG and the code is spaced for typing', () {
    final svg = qrSvg('https://chargekaro.in/q/k7m2q9x4c8r1tz');
    expect(svg, startsWith('<svg'));
    expect(RegExp(r'viewBox="0 0 (\d+) \1"').hasMatch(svg), isTrue, reason: 'square with a quiet zone');
    const s = QrSticker(kind: 'restaurant', code: 'k7m2q9x4c8r1tz', url: 'u', title: 'A & B <Tiffin>');
    expect(s.spacedCode, 'k7m2 q9x4 c8r1 tz');
    expect(stickerSheetHtml([s]), contains('A &amp; B &lt;Tiffin&gt;'));
    expect(stickerFileName('Annapurna Tiffin!'), 'chargekaro-qr-annapurna-tiffin.html');
  });
}
