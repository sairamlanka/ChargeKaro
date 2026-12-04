import 'package:admin_panel/pages/support_page.dart';
import 'package:admin_panel/shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';

const _support = PlatformAccess(
  isStaff: true,
  role: PlatformRole.customerSupport,
  permissions: {PlatformPermission.supportRead, PlatformPermission.supportHandle},
);

void main() {
  testWidgets('customer support sees only Support and Notifications, with the waiting count', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        platformAccessProvider.overrideWith((_) async => _support),
        unreadNotificationsProvider.overrideWith((_) async => 0),
        supportOverviewProvider.overrideWith((_) async => const SupportOverview(waiting: 3, canHandle: true)),
      ],
      child: const MaterialApp(home: AdminShell(location: '/', child: Text('page body'))),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Support'), findsOneWidget);
    expect(find.byKey(const Key('notifications-bell')), findsOneWidget);
    for (final hidden in ['Dashboard', 'Bookings', 'Users', 'Finance', 'Admins', 'Settings', 'Applications']) {
      expect(find.text(hidden), findsNothing, reason: hidden);
    }
    expect(find.text('3'), findsOneWidget, reason: 'queue badge');
    final rail = tester.widget<NavigationRail>(find.byType(NavigationRail));
    expect(rail.selectedIndex, 0, reason: "'/' highlights Support for support-only staff");
  });

  test('support home only when the dashboard is not available', () {
    expect(supportIsHome(_support), isTrue);
    expect(supportIsHome(const PlatformAccess(isStaff: true, role: PlatformRole.platformAdmin)), isFalse);
    expect(
      supportIsHome(const PlatformAccess(
        isStaff: true,
        role: PlatformRole.admin,
        permissions: {PlatformPermission.supportRead, PlatformPermission.reportsOperational},
      )),
      isFalse,
    );
  });

  test('ticket JSON parses staff fields and contact visibility', () {
    final d = SupportTicketDetail.fromJson({
      'id': 't1',
      'reference': 'TKAAAA1111',
      'category': 'payment',
      'subject': 'Charged twice',
      'status': 'open',
      'created_at': '2026-11-20T10:00:00Z',
      'last_message_at': '2026-11-20T10:00:00Z',
      'waiting_minutes': 17,
      'overdue': true,
      'customer_first_name': 'Ravi',
      'can_accept': true,
      'customer': {'first_name': 'Ravi', 'contact_hidden': true, 'bookings_total': 4},
      'messages': [
        {'id': 'm1', 'author_kind': 'customer', 'body': 'Hello', 'created_at': '2026-11-20T10:00:00Z'},
        {'id': 'm2', 'author_kind': 'support', 'body': 'Note', 'internal': true, 'created_at': '2026-11-20T10:05:00Z'},
      ],
    });
    expect(d.ticket.status, SupportStatus.open);
    expect(d.ticket.overdue, isTrue);
    expect(d.ticket.waitingMinutes, 17);
    expect(d.canAccept, isTrue);
    expect(d.customer!.contactHidden, isTrue);
    expect(d.customer!.phone, isNull);
    expect(d.messages.last.internal, isTrue);
    expect(PlatformRole.tryParse('customer_support'), PlatformRole.customerSupport);
  });

  for (final width in [1400.0, 400.0]) {
    testWidgets('queue and ticket pages render at ${width.toInt()} px', (tester) async {
      tester.view.physicalSize = Size(width, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_app(const SupportPage()));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Accept'), findsOneWidget);
      expect(find.textContaining('waiting 17 min'), findsOneWidget);
      await tester.pumpWidget(_app(const SupportTicketPage(id: 't1')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Internal note'), findsWidgets);
      expect(find.text('+919800000000'), findsOneWidget);
      expect(find.text('Send and resolve'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }
}

class _FakeRepo implements SupportRepository {
  @override
  Future<SupportOverview> overview() async => const SupportOverview(waiting: 1, overdue: 1, canHandle: true);

  @override
  Future<List<SupportTicket>> tickets({String view = 'queue', String? search, int limit = 100}) async => [
        SupportTicket(
          id: 't1',
          reference: 'TKAAAA1111',
          category: 'payment',
          subject: 'Charged twice for one booking',
          status: SupportStatus.open,
          createdAt: DateTime.utc(2026, 11, 20, 10),
          lastMessageAt: DateTime.utc(2026, 11, 20, 10),
          waitingMinutes: 17,
          overdue: true,
          customerFirstName: 'Ravi',
          lastMessage: 'I paid two times',
        ),
      ];

  @override
  Future<SupportTicketDetail> ticket(String id) async => SupportTicketDetail.fromJson({
        'id': 't1',
        'reference': 'TKAAAA1111',
        'category': 'payment',
        'subject': 'Charged twice',
        'status': 'in_progress',
        'created_at': '2026-11-20T10:00:00Z',
        'last_message_at': '2026-11-20T10:00:00Z',
        'assigned_to_me': true,
        'assignee_name': 'Asha',
        'can_act': true,
        'customer': {'first_name': 'Ravi', 'full_name': 'Ravi Kumar', 'phone': '+919800000000', 'contact_hidden': false},
        'booking': {
          'id': 'b1', 'reference': 'CK1234567890', 'status': 'confirmed', 'payment_status': 'paid', 'fee_paise': 1200,
          'starts_at': '2026-11-20T11:00:00Z', 'ends_at': '2026-11-20T11:30:00Z', 'station_name': 'JPT Station',
        },
        'messages': [
          {'id': 'm1', 'author_kind': 'customer', 'body': 'Hello', 'created_at': '2026-11-20T10:00:00Z'},
          {'id': 'm2', 'author_kind': 'system', 'body': 'Asha is looking into this.', 'created_at': '2026-11-20T10:01:00Z'},
          {'id': 'm3', 'author_kind': 'support', 'author_name': 'Asha', 'body': 'Checking', 'internal': true, 'created_at': '2026-11-20T10:05:00Z'},
        ],
      });

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _app(Widget page) => ProviderScope(
      overrides: [
        platformAccessProvider.overrideWith((_) async => _support),
        supportRepositoryProvider.overrideWithValue(_FakeRepo()),
      ],
      child: MaterialApp(home: Scaffold(body: page)),
    );
