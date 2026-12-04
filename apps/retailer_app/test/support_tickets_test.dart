import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:retailer_app/data/local_store.dart';
import 'package:retailer_app/state/providers.dart';
import 'package:retailer_app/ui/profile/support_tickets_screen.dart';
import 'package:shared_models/shared_models.dart';

import 'support.dart';

void main() {
  late LocalStore store;
  setUp(() async => store = await LocalStore.memory());

  testWidgets('raise a ticket: sends category, subject and message, then opens the ticket', (t) async {
    usePhone(t);
    final repo = mockRepo(userId: 'u1');
    when(() => repo.myBookings()).thenAnswer((_) async => const []);
    when(() => repo.createSupportTicket(
          category: any(named: 'category'),
          subject: any(named: 'subject'),
          message: any(named: 'message'),
          bookingId: any(named: 'bookingId'),
        )).thenAnswer((_) async => (id: 't1', reference: 'TKAAAA1111'));
    await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)], child: const NewSupportTicketScreen()));
    await settle(t);
    expect(find.text('Raise a ticket'), findsWidgets);
    await t.tap(find.text('Payment'));
    await t.enterText(find.byType(TextField).at(0), 'Charged twice');
    await t.enterText(find.byType(TextField).at(1), 'I was charged two times for one booking');
    await settle(t);
    await tapVisible(t, find.text('Send ticket'));
    await settle(t);
    verify(() => repo.createSupportTicket(
          category: 'payment',
          subject: 'Charged twice',
          message: 'I was charged two times for one booking',
          bookingId: null,
        )).called(1);
  });

  testWidgets('ticket screen shows the conversation and a reply box; closed tickets cannot be answered', (t) async {
    usePhone(t);
    final repo = mockRepo(userId: 'u1');
    Map<String, Object?> json(String status, bool canReply) => {
          'id': 't1',
          'reference': 'TKAAAA1111',
          'category': 'payment',
          'subject': 'Charged twice',
          'status': status,
          'created_at': '2026-11-20T10:00:00Z',
          'last_message_at': '2026-11-20T10:10:00Z',
          'assignee_name': 'Asha',
          'can_reply': canReply,
          'messages': [
            {'id': 'm1', 'author_kind': 'customer', 'body': 'I paid two times', 'created_at': '2026-11-20T10:00:00Z'},
            {'id': 'm2', 'author_kind': 'support', 'author_name': 'Asha', 'body': 'Please share the UPI reference', 'created_at': '2026-11-20T10:10:00Z'},
          ],
        };
    when(() => repo.supportTicket('t1')).thenAnswer((_) async => SupportTicketDetail.fromJson(json('waiting_customer', true)));
    await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)], child: const SupportTicketScreen(ticketId: 't1')));
    await settle(t);
    expect(t.takeException(), isNull);
    expect(find.text('Please share the UPI reference'), findsOneWidget);
    expect(find.text('Waiting for your reply'), findsOneWidget);
    expect(find.text('Write a reply'), findsOneWidget);
    expect(find.text('My problem is solved'), findsOneWidget);

    when(() => repo.supportTicket('t2')).thenAnswer((_) async => SupportTicketDetail.fromJson({...json('closed', false), 'id': 't2'}));
    await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)], child: const SupportTicketScreen(ticketId: 't2')));
    await settle(t);
    expect(find.text('Write a reply'), findsNothing);
    expect(find.textContaining('This ticket is closed'), findsOneWidget);
  });

  testWidgets('guests are asked to sign in', (t) async {
    usePhone(t);
    final repo = mockRepo();
    await t.pumpWidget(harness(store: store, overrides: [retailRepositoryProvider.overrideWithValue(repo)], child: const SupportTicketsScreen()));
    await settle(t);
    expect(find.text('Sign in to raise a support ticket'), findsOneWidget);
  });
}
