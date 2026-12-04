import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../common/fallback.dart';
import '../common/format.dart';
import '../common/widgets.dart';

/// The signed-in customer's support tickets (newest activity first).
final mySupportTicketsProvider = FutureProvider.autoDispose<List<SupportTicket>>((ref) async {
  if (ref.watch(customerIdProvider).value == null) return const [];
  return ref.watch(retailRepositoryProvider).mySupportTickets();
});

final supportTicketProvider = FutureProvider.autoDispose.family<SupportTicketDetail, String>(
  (ref, id) => ref.watch(retailRepositoryProvider).supportTicket(id),
);

String ticketCategoryLabel(L l, String c) => l(switch (c) {
      'booking' => K.ticketCatBooking,
      'payment' => K.ticketCatPayment,
      'refund' => K.ticketCatRefund,
      'charging' => K.ticketCatCharging,
      'account' => K.ticketCatAccount,
      'app' => K.ticketCatApp,
      _ => K.ticketCatOther,
    });

String ticketStatusLabel(L l, SupportStatus s) => l(switch (s) {
      SupportStatus.open => K.ticketStatusOpen,
      SupportStatus.inProgress => K.ticketStatusInProgress,
      SupportStatus.waitingCustomer => K.ticketStatusWaiting,
      SupportStatus.resolved => K.ticketStatusResolved,
      SupportStatus.closed => K.ticketStatusClosed,
    });

StatusTone _tone(SupportStatus s) => switch (s) {
      SupportStatus.open => StatusTone.warning,
      SupportStatus.inProgress => StatusTone.info,
      SupportStatus.waitingCustomer => StatusTone.danger,
      SupportStatus.resolved => StatusTone.success,
      SupportStatus.closed => StatusTone.neutral,
    };

/// Profile > My support tickets.
class SupportTicketsScreen extends ConsumerWidget {
  const SupportTicketsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final signedIn = ref.watch(customerIdProvider).value != null;
    return Scaffold(
      appBar: AppBar(title: Text(l(K.ticketsTitle))),
      floatingActionButton: signedIn
          ? FloatingActionButton.extended(
              onPressed: () => context.push('/support/new'),
              icon: const Icon(Icons.add_comment_rounded),
              label: Text(l(K.ticketRaise)),
            )
          : null,
      body: !signedIn
          ? EmptyState(
              icon: Icons.support_agent_rounded,
              title: l(K.ticketsSignIn),
              action: FilledButton(onPressed: () => context.push('/sign-in?next=/support'), child: Text(l(K.signIn))),
            )
          : RefreshIndicator(
              onRefresh: () async => ref.invalidate(mySupportTicketsProvider),
              child: AsyncView(
                value: ref.watch(mySupportTicketsProvider),
                onRetry: () => ref.invalidate(mySupportTicketsProvider),
                builder: (list) => list.isEmpty
                    ? ListView(children: [
                        const SizedBox(height: 60),
                        EmptyState(icon: Icons.support_agent_rounded, title: l(K.ticketsEmpty), message: l(K.ticketsEmptyHint)),
                      ])
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
                        itemCount: list.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (_, i) {
                          final tk = list[i];
                          return Card(
                            child: ListTile(
                              leading: tk.unread
                                  ? const Badge(smallSize: 10, backgroundColor: Color(0xFFEF4444), child: Icon(Icons.mark_chat_unread_rounded))
                                  : const Icon(Icons.chat_bubble_outline_rounded),
                              title: Text(tk.subject, style: t.textTheme.titleSmall?.copyWith(fontWeight: tk.unread ? FontWeight.w800 : null)),
                              subtitle: Text([
                                l(K.ticketNumber, {'ref': tk.reference}),
                                ticketCategoryLabel(l, tk.category),
                                f.ago(tk.lastMessageAt, DateTime.now()),
                              ].join(' · ')),
                              trailing: StatusChip(ticketStatusLabel(l, tk.status), tone: _tone(tk.status)),
                              onTap: () => context.push('/support/t/${tk.id}'),
                            ),
                          );
                        },
                      ),
              ),
            ),
    );
  }
}

/// Raise a ticket. [bookingId] pre-selects a booking (from the booking's help sheet).
class NewSupportTicketScreen extends ConsumerStatefulWidget {
  const NewSupportTicketScreen({super.key, this.bookingId});
  final String? bookingId;

  @override
  ConsumerState<NewSupportTicketScreen> createState() => _NewSupportTicketScreenState();
}

class _NewSupportTicketScreenState extends ConsumerState<NewSupportTicketScreen> {
  late String _category = widget.bookingId == null ? 'app' : 'booking';
  late String? _bookingId = widget.bookingId;
  final _subject = TextEditingController();
  final _message = TextEditingController();
  bool _busy = false;
  Object? _error;

  @override
  void dispose() {
    _subject.dispose();
    _message.dispose();
    super.dispose();
  }

  bool get _valid => _subject.text.trim().length >= 3 && _message.text.trim().length >= 10;

  Future<void> _send() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await ref.read(retailRepositoryProvider).createSupportTicket(
            category: _category,
            subject: _subject.text,
            message: _message.text,
            bookingId: _bookingId,
          );
      ref.invalidate(mySupportTicketsProvider);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.l(K.ticketSent, {'ref': r.reference}))));
      context.pushReplacement('/support/t/${r.id}');
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final bookings = ref.watch(myBookingsProvider).value ?? const [];
    final recent = bookings.take(20).toList();
    if (_bookingId != null && !recent.any((b) => b.id == _bookingId)) {
      final b = bookings.where((b) => b.id == _bookingId).firstOrNull;
      if (b != null) recent.insert(0, b);
    }
    return Scaffold(
      appBar: AppBar(title: Text(l(K.ticketRaise))),
      body: PageBody(children: [
        Text(l(K.ticketRaiseHint), style: t.textTheme.bodyMedium),
        const SizedBox(height: 16),
        Text(l(K.ticketCategory), style: t.textTheme.titleSmall),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final c in supportCategories)
            ChoiceChip(
              label: Text(ticketCategoryLabel(l, c)),
              selected: _category == c,
              onSelected: (_) => setState(() => _category = c),
            ),
        ]),
        const SizedBox(height: 16),
        if (recent.isNotEmpty) ...[
          DropdownButtonFormField<String?>(
            initialValue: recent.any((b) => b.id == _bookingId) ? _bookingId : null,
            isExpanded: true,
            decoration: InputDecoration(labelText: l(K.ticketBooking)),
            items: [
              DropdownMenuItem(value: null, child: Text(l(K.ticketNoBooking))),
              for (final b in recent)
                DropdownMenuItem(
                  value: b.id,
                  child: Text('${b.reference} · ${b.stationName} · ${f.dateTime(b.startAt)}', overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (v) => setState(() => _bookingId = v),
          ),
          const SizedBox(height: 12),
        ],
        TextField(
          controller: _subject,
          maxLength: 120,
          textCapitalization: TextCapitalization.sentences,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(labelText: l(K.ticketSubject), hintText: l(K.ticketSubjectHint)),
        ),
        const SizedBox(height: 4),
        TextField(
          controller: _message,
          minLines: 4,
          maxLines: 8,
          maxLength: 2000,
          textCapitalization: TextCapitalization.sentences,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(labelText: l(K.ticketDescribe), hintText: l(K.ticketDescribeHint), alignLabelWithHint: true),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(localizedFailureMessage(l, failureOf(_error!)), style: TextStyle(color: t.colorScheme.error)),
          ),
        const SizedBox(height: 8),
        GradientButton(label: l(K.ticketSend), icon: Icons.send_rounded, busy: _busy, onPressed: _valid && !_busy ? _send : null),
      ]),
    );
  }
}

/// One ticket: the conversation with support, and a reply box.
class SupportTicketScreen extends ConsumerStatefulWidget {
  const SupportTicketScreen({super.key, required this.ticketId});
  final String ticketId;

  @override
  ConsumerState<SupportTicketScreen> createState() => _SupportTicketScreenState();
}

class _SupportTicketScreenState extends ConsumerState<SupportTicketScreen> {
  final _reply = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _reply.dispose();
    super.dispose();
  }

  void _refresh() {
    ref.invalidate(supportTicketProvider(widget.ticketId));
    ref.invalidate(mySupportTicketsProvider);
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
      _refresh();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(localizedFailureMessage(context.l, failureOf(e)))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final data = ref.watch(supportTicketProvider(widget.ticketId));
    final repo = ref.read(retailRepositoryProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(data.value == null ? l(K.ticketsTitle) : l(K.ticketNumber, {'ref': data.value!.ticket.reference})),
        actions: [IconButton(tooltip: l(K.refresh), onPressed: _refresh, icon: const Icon(Icons.refresh_rounded))],
      ),
      body: AsyncView(
        value: data,
        onRetry: _refresh,
        builder: (d) {
          final tk = d.ticket;
          return Column(children: [
            Expanded(
              child: RefreshIndicator(
                onRefresh: () async => _refresh(),
                child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 16), children: [
                  Text(tk.subject, style: t.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
                  const SizedBox(height: 6),
                  Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    StatusChip(ticketStatusLabel(l, tk.status), tone: _tone(tk.status)),
                    Text(ticketCategoryLabel(l, tk.category), style: t.textTheme.bodySmall),
                    if (tk.bookingReference != null)
                      ActionChip(
                        avatar: const Icon(Icons.receipt_long_rounded, size: 16),
                        label: Text(l(K.ticketBookingRef, {'ref': tk.bookingReference})),
                        onPressed: tk.bookingId == null ? null : () => context.push('/booking/${tk.bookingId}'),
                      ),
                    if (tk.assigneeName != null) Text(l(K.ticketHandledBy, {'name': tk.assigneeName}), style: t.textTheme.bodySmall),
                  ]),
                  const SizedBox(height: 12),
                  for (final m in d.messages) _CustomerBubble(m, time: f.dateTime(m.createdAt)),
                  if (!d.canReply)
                    Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: Text(l(K.ticketClosedNote), textAlign: TextAlign.center, style: t.textTheme.bodySmall),
                    ),
                  if (d.canReply && tk.status != SupportStatus.closed)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Center(
                        child: TextButton.icon(
                          icon: const Icon(Icons.check_circle_outline_rounded),
                          label: Text(l(K.ticketSolved)),
                          onPressed: _busy
                              ? null
                              : () async {
                                  final ok = await showDialog<bool>(
                                    context: context,
                                    builder: (ctx) => AlertDialog(
                                      content: Text(l(K.ticketSolvedConfirm)),
                                      actions: [
                                        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(l(K.cancel))),
                                        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(l(K.ticketSolved))),
                                      ],
                                    ),
                                  );
                                  if (ok == true) await _run(() => repo.closeSupportTicket(tk.id));
                                },
                        ),
                      ),
                    ),
                ]),
              ),
            ),
            if (d.canReply)
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 8, 8),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                    Expanded(
                      child: TextField(
                        controller: _reply,
                        minLines: 1,
                        maxLines: 5,
                        maxLength: 2000,
                        textCapitalization: TextCapitalization.sentences,
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(hintText: l(K.ticketReplyHint), counterText: ''),
                      ),
                    ),
                    const SizedBox(width: 4),
                    IconButton.filled(
                      tooltip: l(K.send),
                      onPressed: _busy || _reply.text.trim().isEmpty
                          ? null
                          : () => _run(() async {
                                await repo.replySupportTicket(tk.id, _reply.text);
                                _reply.clear();
                              }),
                      icon: const Icon(Icons.send_rounded),
                    ),
                  ]),
                ),
              ),
          ]);
        },
      ),
    );
  }
}

class _CustomerBubble extends StatelessWidget {
  const _CustomerBubble(this.m, {required this.time});
  final SupportMessage m;
  final String time;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    final s = t.colorScheme;
    if (m.isSystem) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text('${m.body} · $time', textAlign: TextAlign.center, style: t.textTheme.bodySmall),
      );
    }
    final mine = m.fromCustomer;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.8),
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: mine ? s.primaryContainer : s.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              '${mine ? l(K.ticketYou) : (m.authorName == null ? l(K.ticketSupport) : '${m.authorName} · ${l(K.ticketSupport)}')} · $time',
              style: t.textTheme.labelSmall,
            ),
            const SizedBox(height: 4),
            SelectableText(m.body),
          ]),
        ),
      ),
    );
  }
}
