import 'package:business_app/pages/checkin/checkin_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_models/shared_models.dart';

Booking _booking({String status = 'confirmed', String payment = 'paid', int charge = 50000, double? delivered}) => Booking.fromJson({
      'id': 'b1',
      'reference': 'CKABCDEFGHJK',
      'station_id': 's1',
      'charging_point_id': 'p1',
      'start_at': '2026-11-23T10:00:00Z',
      'end_at': '2026-11-23T11:00:00Z',
      'status': status,
      'payment_status': payment,
      'booking_fee_paise': 1200,
      'charge_amount_paise': charge,
      'charge_kwh': 25,
      'delivered_kwh': delivered,
      'charge_paid': charge > 0 && payment == 'paid',
    });

Widget _wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  test('booking parses the prepaid bill', () {
    final b = _booking();
    expect(b.prepaid, isTrue);
    expect(b.total.paise, 51200);
    expect(b.chargeKwh, 25);
    expect(_booking(charge: 0).prepaid, isFalse);
  });

  test('fmtKwh trims zeros', () {
    expect(fmtKwh(25), '25 kWh');
    expect(fmtKwh(12.5), '12.5 kWh');
    expect(fmtKwh(12.25), '12.25 kWh');
  });

  testWidgets('banner says paid, start charging only after payment', (tester) async {
    await tester.pumpWidget(_wrap(PrepaidBanner(booking: _booking())));
    expect(find.textContaining('Paid ₹500'), findsOneWidget);
    expect(find.textContaining('Start charging'), findsOneWidget);

    await tester.pumpWidget(_wrap(PrepaidBanner(booking: _booking(status: 'payment_pending', payment: 'pending'))));
    expect(find.text('Waiting for payment'), findsOneWidget);
    expect(find.textContaining('Start charging'), findsNothing);
  });

  testWidgets('units dialog caps at the paid units', (tester) async {
    double? result = -1;
    await tester.pumpWidget(_wrap(Builder(
      builder: (context) => TextButton(onPressed: () async => result = await askDeliveredUnits(context, _booking(status: 'in_progress')), child: const Text('go')),
    )));
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Paid for 25 kWh'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('delivered-kwh')), 'abc');
    await tester.tap(find.byKey(const Key('delivered-kwh-ok')));
    await tester.pump();
    expect(find.textContaining('Enter the units'), findsWidgets);

    await tester.enterText(find.byKey(const Key('delivered-kwh')), '18.4');
    await tester.tap(find.byKey(const Key('delivered-kwh-ok')));
    await tester.pumpAndSettle();
    expect(result, 18.4);

    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('delivered-kwh')), '40');
    await tester.tap(find.byKey(const Key('delivered-kwh-ok')));
    await tester.pumpAndSettle();
    expect(result, 25);
  });
}
