import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_ui/shared_ui.dart';

void main() {
  group('RouteMemory', () {
    test('restores a recent screen, ignores old or broken values, clears', () async {
      String? stored;
      var now = DateTime(2026, 11, 30, 10);
      final m = RouteMemory(read: () => stored, write: (v) async => stored = v, clock: () => now);
      expect(m.restore(), isNull);
      m.remember('/station/s1?date=2026-11-30');
      expect(stored, '${now.millisecondsSinceEpoch}|/station/s1?date=2026-11-30');
      now = now.add(const Duration(minutes: 59));
      expect(m.restore(), '/station/s1?date=2026-11-30');
      now = now.add(const Duration(minutes: 2));
      expect(m.restore(), isNull, reason: 'older than an hour');
      stored = 'garbage';
      expect(m.restore(), isNull);
      m.remember('/help');
      m.clear();
      expect(stored, isNull);
    });
  });

  group('AppBackButtonDispatcher', () {
    testWidgets('goes to the parent; on the home screen warns once, then lets the app close', (t) async {
      final key = GlobalKey<ScaffoldMessengerState>();
      var here = '/bookings';
      var now = DateTime(2026, 11, 30, 10);
      var exited = 0;
      final d = AppBackButtonDispatcher(
        location: () => here,
        parentOf: (l) => l == '/' ? null : '/',
        goTo: (l) => here = l,
        messengerKey: key,
        onExit: () => exited++,
        clock: () => now,
      );
      await t.pumpWidget(MaterialApp(scaffoldMessengerKey: key, home: const Scaffold()));

      expect(d.handleNothingToPop(), isTrue);
      expect(here, '/');
      expect(d.handleNothingToPop(), isTrue);
      await t.pump();
      expect(find.text('Press back again to exit'), findsOneWidget);
      now = now.add(const Duration(seconds: 3));
      expect(d.handleNothingToPop(), isTrue, reason: 'too late: warns again');
      now = now.add(const Duration(seconds: 1));
      expect(d.handleNothingToPop(), isFalse);
      expect(exited, 1);
    });
  });
}
