import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../shell.dart';

typedef _ListArgs = ({String view, String search});

final supportOverviewProvider =
    FutureProvider.autoDispose<SupportOverview>((ref) => ref.watch(supportRepositoryProvider).overview());

final _ticketsProvider = FutureProvider.autoDispose.family<List<SupportTicket>, _ListArgs>(
    (ref, a) => ref.watch(supportRepositoryProvider).tickets(view: a.view, search: a.search));

final _ticketProvider =
    FutureProvider.autoDispose.family<SupportTicketDetail, String>((ref, id) => ref.watch(supportRepositoryProvider).ticket(id));

final _agentsProvider = FutureProvider.autoDispose<List<SupportAgent>>((ref) => ref.watch(supportRepositoryProvider).agents());

StatusTone supportTone(SupportStatus s) => switch (s) {
      SupportStatus.open => StatusTone.warning,
      SupportStatus.inProgress => StatusTone.info,
      SupportStatus.waitingCustomer => StatusTone.neutral,
      SupportStatus.resolved => StatusTone.success,
      SupportStatus.closed => StatusTone.neutral,
    };

String _waiting(int minutes) => minutes < 60 ? '$minutes min' : '${minutes ~/ 60} h ${minutes % 60} min';

/// Customer support tickets: the queue (oldest first), my tickets, all
/// accepted tickets and finished ones. Refreshes every 30 seconds.
class SupportPage extends ConsumerStatefulWidget {
  const SupportPage({super.key});

  @override
  ConsumerState<SupportPage> createState() => _SupportPageState();
}

class _SupportPageState extends ConsumerState<SupportPage> {
  String _view = 'queue';
  String _search = '';
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _refresh() {
    if (!mounted) return;
    ref.invalidate(supportOverviewProvider);
    ref.invalidate(_ticketsProvider);
  }

  @override
  Widget build(BuildContext context) {
    final overview = ref.watch(supportOverviewProvider);
    final args = (view: _view, search: _search);
    final data = ref.watch(_ticketsProvider(args));
    final o = overview.value;
    final t = Theme.of(context);
    return RequiresPermission(
      PlatformPermission.supportRead,
      child: PageFrame(
        title: 'Support tickets',
        actions: [
          SizedBox(
            width: 220,
            child: TextField(
              decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Ticket, subject or booking'),
              onSubmitted: (v) => setState(() => _search = v.trim()),
            ),
          ),
          IconButton(tooltip: 'Refresh', onPressed: _refresh, icon: const Icon(Icons.refresh)),
        ],
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (o != null) _Stats(o, onView: (v) => setState(() => _view = v)),
          const SizedBox(height: 16),
          SegmentedButton<String>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(value: 'queue', label: Text('Queue${o == null ? '' : ' (${o.waiting})'}')),
              ButtonSegment(value: 'mine', label: Text('My tickets${o == null ? '' : ' (${o.mine})'}')),
              const ButtonSegment(value: 'active', label: Text('All active')),
              const ButtonSegment(value: 'done', label: Text('Done')),
            ],
            selected: {_view},
            onSelectionChanged: (s) => setState(() => _view = s.first),
          ),
          const SizedBox(height: 12),
          if (_view == 'queue' && o != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                'Oldest first. A ticket not accepted within ${o.acceptSlaMinutes} minutes is emailed to the support inbox.',
                style: t.textTheme.bodySmall,
              ),
            ),
          AsyncView(
            value: data,
            onRetry: _refresh,
            builder: (list) => list.isEmpty
                ? EmptyState(
                    icon: Icons.support_agent_rounded,
                    title: switch (_view) {
                      'queue' => 'No tickets waiting',
                      'mine' => 'You have no open tickets',
                      _ => 'No tickets here',
                    },
                    message: _view == 'mine' ? 'Accept a ticket from the queue to start.' : null,
                  )
                : Card(
                    child: Column(children: [
                      for (final tk in list) ...[
                        _TicketRow(tk, canAccept: o?.canHandle ?? false, onChanged: _refresh),
                        if (tk != list.last) const Divider(height: 1),
                      ],
                    ]),
                  ),
          ),
        ]),
      ),
    );
  }
}

class _Stats extends StatelessWidget {
  const _Stats(this.o, {required this.onView});
  final SupportOverview o;
  final ValueChanged<String> onView;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return LayoutBuilder(builder: (context, c) {
      final cols = (c.maxWidth / 200).floor().clamp(2, 5);
      final w = (c.maxWidth - (cols - 1) * 12) / cols;
      final tiles = [
        MetricTile(label: 'Waiting', count: o.waiting, icon: Icons.hourglass_top_rounded, accent: Brand.amber, onTap: () => onView('queue')),
        MetricTile(
          label: 'Over ${o.acceptSlaMinutes} min',
          count: o.overdue,
          caption: 'not accepted yet',
          icon: Icons.alarm_rounded,
          accent: t.colorScheme.error,
          onTap: () => onView('queue'),
        ),
        MetricTile(
          label: 'My tickets',
          count: o.mine,
          caption: o.mineUnread > 0 ? '${o.mineUnread} with new replies' : null,
          icon: Icons.person_rounded,
          accent: Brand.ocean,
          onTap: () => onView('mine'),
        ),
        MetricTile(label: 'All active', count: o.active, icon: Icons.forum_rounded, accent: const Color(0xFF7C3AED), onTap: () => onView('active')),
        MetricTile(label: 'Resolved today', count: o.resolvedToday, icon: Icons.task_alt_rounded, accent: Brand.green, onTap: () => onView('done')),
      ];
      return Wrap(spacing: 12, runSpacing: 12, children: [for (final tile in tiles) SizedBox(width: w, child: tile)]);
    });
  }
}

class _TicketRow extends ConsumerWidget {
  const _TicketRow(this.tk, {required this.canAccept, required this.onChanged});
  final SupportTicket tk;
  final bool canAccept;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    final open = tk.status == SupportStatus.open;
    return ListTile(
      leading: tk.unread
          ? Badge(smallSize: 10, child: Icon(Icons.mark_chat_unread_rounded, color: t.colorScheme.primary))
          : Icon(open ? Icons.inbox_rounded : Icons.chat_bubble_outline_rounded),
      title: Text('${tk.reference} · ${tk.subject}', maxLines: 1, overflow: TextOverflow.ellipsis,
          style: tk.unread ? const TextStyle(fontWeight: FontWeight.w700) : null),
      subtitle: Text(
        [
          supportCategoryLabel(tk.category),
          tk.customerFirstName ?? 'Customer',
          if (tk.bookingReference != null) 'Booking ${tk.bookingReference}',
          if (open && tk.waitingMinutes != null) 'waiting ${_waiting(tk.waitingMinutes!)}' else Fmt.relative(tk.lastMessageAt),
          if (!open && tk.assigneeName != null) tk.assignedToMe ? 'you' : tk.assigneeName!,
          if (tk.lastMessage != null) '\n${tk.lastMessage}',
        ].join(' · ').replaceAll(' · \n', '\n'),
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        style: open && tk.overdue ? TextStyle(color: t.colorScheme.error) : null,
      ),
      isThreeLine: tk.lastMessage != null,
      trailing: open && canAccept
          ? FilledButton(
              onPressed: () async {
                final ok = await runAction(context, () => ref.read(supportRepositoryProvider).accept(tk.id), success: 'Ticket ${tk.reference} is yours.');
                if (!context.mounted) return;
                onChanged();
                if (ok) context.go('/support/${tk.id}');
              },
              child: const Text('Accept'),
            )
          : StatusChip(tk.status.label, tone: supportTone(tk.status)),
      onTap: () => context.go('/support/${tk.id}'),
    );
  }
}

// ---------------------------------------------------------------------------
// Ticket detail
// ---------------------------------------------------------------------------

class SupportTicketPage extends ConsumerStatefulWidget {
  const SupportTicketPage({super.key, required this.id});
  final String id;

  @override
  ConsumerState<SupportTicketPage> createState() => _SupportTicketPageState();
}

class _SupportTicketPageState extends ConsumerState<SupportTicketPage> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) ref.invalidate(_ticketProvider(widget.id));
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _changed() {
    ref.invalidate(_ticketProvider(widget.id));
    ref.invalidate(_ticketsProvider);
    ref.invalidate(supportOverviewProvider);
  }

  @override
  Widget build(BuildContext context) {
    final data = ref.watch(_ticketProvider(widget.id));
    return RequiresPermission(
      PlatformPermission.supportRead,
      child: PageFrame(
        title: data.value == null ? 'Support ticket' : 'Ticket ${data.value!.ticket.reference}',
        actions: [
          OutlinedButton.icon(onPressed: () => context.go('/support'), icon: const Icon(Icons.arrow_back), label: const Text('All tickets')),
          IconButton(tooltip: 'Refresh', onPressed: () => ref.invalidate(_ticketProvider(widget.id)), icon: const Icon(Icons.refresh)),
        ],
        child: AsyncView(
          value: data,
          onRetry: () => ref.invalidate(_ticketProvider(widget.id)),
          builder: (d) => LayoutBuilder(builder: (context, c) {
            final info = _InfoPanel(d, onChanged: _changed);
            final convo = _Conversation(d, onChanged: _changed);
            if (c.maxWidth < 900) {
              return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [info, const SizedBox(height: 16), convo]);
            }
            return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(flex: 3, child: convo),
              const SizedBox(width: 16),
              SizedBox(width: 340, child: info),
            ]);
          }),
        ),
      ),
    );
  }
}

class _InfoPanel extends ConsumerWidget {
  const _InfoPanel(this.d, {required this.onChanged});
  final SupportTicketDetail d;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tk = d.ticket;
    final t = Theme.of(context);
    final repo = ref.read(supportRepositoryProvider);
    Widget kv(String k, String v, {bool copy = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 110, child: Text(k, style: t.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600))),
            Expanded(child: SelectableText(v)),
            if (copy)
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: 'Copy',
                icon: const Icon(Icons.copy_rounded, size: 16),
                onPressed: () => Clipboard.setData(ClipboardData(text: v)),
              ),
          ]),
        );
    final cu = d.customer;
    final b = d.booking;
    final active = tk.status == SupportStatus.inProgress || tk.status == SupportStatus.waitingCustomer;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionCard(
        title: 'Ticket',
        trailing: StatusChip(tk.status.label, tone: supportTone(tk.status)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tk.subject, style: t.textTheme.titleMedium),
          const SizedBox(height: 8),
          kv('Category', supportCategoryLabel(tk.category)),
          kv('Raised', Fmt.dateTime(tk.createdAt)),
          if (tk.status == SupportStatus.open && tk.waitingMinutes != null)
            kv('Waiting', _waiting(tk.waitingMinutes!) + (tk.overdue ? ' (over the limit)' : '')),
          if (tk.acceptedAt != null) kv('Accepted', Fmt.dateTime(tk.acceptedAt!)),
          kv('Handled by', tk.assigneeName == null ? 'Nobody yet' : (tk.assignedToMe ? 'You' : tk.assigneeName!)),
          if (tk.escalatedAt != null) kv('Escalated', Fmt.dateTime(tk.escalatedAt!)),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            if (d.canAccept)
              FilledButton.icon(
                icon: const Icon(Icons.how_to_reg_rounded),
                label: const Text('Accept ticket'),
                onPressed: () async {
                  if (await runAction(context, () => repo.accept(tk.id), success: 'Ticket accepted. The customer was told.')) onChanged();
                },
              ),
            if (d.canAct && active)
              OutlinedButton(
                onPressed: () async {
                  if (await runAction(context, () => repo.setStatus(tk.id, SupportStatus.resolved), success: 'Marked as resolved.')) onChanged();
                },
                child: const Text('Resolve'),
              ),
            if (d.canAct && tk.status != SupportStatus.closed)
              OutlinedButton(
                onPressed: () async {
                  final note = await _askText(context, 'Close ticket', 'Note for the customer (optional)', required: false);
                  if (note == null || !context.mounted) return;
                  if (await runAction(context, () => repo.setStatus(tk.id, SupportStatus.closed, note: note.isEmpty ? null : note), success: 'Ticket closed.')) {
                    onChanged();
                  }
                },
                child: const Text('Close'),
              ),
            if (d.canAct && active)
              TextButton(
                onPressed: () async {
                  final note = await _askText(context, 'Put back in the queue', 'Why? (internal, optional)', required: false);
                  if (note == null || !context.mounted) return;
                  if (await runAction(context, () => repo.release(tk.id, note: note.isEmpty ? null : note), success: 'Back in the queue.')) {
                    onChanged();
                  }
                },
                child: const Text('Put back in queue'),
              ),
            if (d.canReassign && !tk.status.finished)
              TextButton.icon(
                icon: const Icon(Icons.swap_horiz_rounded),
                label: const Text('Assign to…'),
                onPressed: () async {
                  final who = await showDialog<SupportAgent>(context: context, builder: (_) => const _AssignDialog());
                  if (who == null || !context.mounted) return;
                  if (await runAction(context, () => repo.assign(tk.id, who.userId), success: 'Assigned to ${who.name}.')) onChanged();
                },
              ),
          ]),
        ]),
      ),
      const SizedBox(height: 12),
      if (cu != null)
        SectionCard(
          title: 'Customer',
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            kv('Name', cu.fullName ?? cu.firstName),
            if (cu.contactHidden)
              Text('Phone and email are shown after you accept this ticket.', style: t.textTheme.bodySmall)
            else ...[
              if (cu.phone != null) kv('Phone', cu.phone!, copy: true),
              if (cu.email != null) kv('Email', cu.email!, copy: true),
            ],
            if (cu.memberSince != null) kv('Customer since', Fmt.date(cu.memberSince!)),
            kv('Bookings', '${cu.bookingsTotal}'),
          ]),
        ),
      if (b != null) ...[
        const SizedBox(height: 12),
        SectionCard(
          title: 'Booking ${b.reference}',
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            kv('Station', [b.stationName, if (b.stationCity != null) b.stationCity!].join(', ')),
            kv('Slot', Fmt.slot(b.startsAt, b.endsAt)),
            kv('Status', BookingStatus.values.where((s) => s.wire == b.status).firstOrNull?.label ?? b.status),
            kv('Payment', BookingPaymentStatus.values.where((s) => s.wire == b.paymentStatus).firstOrNull?.label ?? b.paymentStatus),
            kv('Fee', Money(b.feePaise).format()),
            kv('Checked in', b.checkedInAt == null ? 'No' : Fmt.dateTime(b.checkedInAt!)),
          ]),
        ),
      ],
    ]);
  }
}

class _Conversation extends ConsumerStatefulWidget {
  const _Conversation(this.d, {required this.onChanged});
  final SupportTicketDetail d;
  final VoidCallback onChanged;

  @override
  ConsumerState<_Conversation> createState() => _ConversationState();
}

class _ConversationState extends ConsumerState<_Conversation> {
  final _text = TextEditingController();
  bool _internal = false;
  bool _busy = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _send(SupportStatus? status) async {
    setState(() => _busy = true);
    final ok = await runAction(
      context,
      () => ref.read(supportRepositoryProvider).reply(widget.d.ticket.id, _text.text, internal: _internal, status: _internal ? null : status),
      success: _internal ? 'Note added.' : (status == SupportStatus.resolved ? 'Sent and resolved.' : 'Reply sent.'),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      _text.clear();
      widget.onChanged();
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.d;
    final t = Theme.of(context);
    final canWrite = d.canAct && d.ticket.status != SupportStatus.closed;
    return SectionCard(
      title: 'Conversation',
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final m in d.messages) _Bubble(m),
        const SizedBox(height: 8),
        if (canWrite) ...[
          const Divider(),
          SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: false, icon: Icon(Icons.reply_rounded), label: Text('Reply to customer')),
              ButtonSegment(value: true, icon: Icon(Icons.lock_outline_rounded), label: Text('Internal note')),
            ],
            selected: {_internal},
            onSelectionChanged: (s) => setState(() => _internal = s.first),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _text,
            minLines: 3,
            maxLines: 8,
            maxLength: 2000,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: _internal ? 'Only staff see this note' : 'Write to the customer',
              filled: _internal,
              fillColor: _internal ? Brand.amber.withValues(alpha: 0.08) : null,
            ),
          ),
          Wrap(alignment: WrapAlignment.end, spacing: 8, runSpacing: 8, children: [
            if (!_internal) ...[
              OutlinedButton(
                onPressed: _busy || _text.text.trim().isEmpty ? null : () => _send(SupportStatus.waitingCustomer),
                child: const Text('Send and ask for reply'),
              ),
              OutlinedButton(
                onPressed: _busy || _text.text.trim().isEmpty ? null : () => _send(SupportStatus.resolved),
                child: const Text('Send and resolve'),
              ),
            ],
            FilledButton.icon(
              icon: const Icon(Icons.send_rounded),
              onPressed: _busy || _text.text.trim().isEmpty ? null : () => _send(null),
              label: Text(_internal ? 'Add note' : 'Send'),
            ),
          ]),
        ] else if (d.ticket.status == SupportStatus.open)
          Text(d.canAccept ? 'Accept the ticket to reply.' : 'Waiting for a support agent to accept it.', style: t.textTheme.bodySmall)
        else if (!d.canAct && !d.ticket.status.finished)
          Text('Only ${d.ticket.assigneeName ?? 'the person handling it'} or an admin can reply to this ticket.', style: t.textTheme.bodySmall),
      ]),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble(this.m);
  final SupportMessage m;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final s = t.colorScheme;
    if (m.isSystem) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text('${m.body} · ${Fmt.dateTime(m.createdAt)}', textAlign: TextAlign.center, style: t.textTheme.bodySmall),
      );
    }
    final mine = m.fromSupport;
    final bg = m.internal ? Brand.amber.withValues(alpha: 0.15) : (mine ? s.primaryContainer : s.surfaceContainerHighest);
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(14)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              [
                m.internal ? 'Internal note' : (m.authorName ?? (mine ? 'Support' : 'Customer')),
                if (m.internal && m.authorName != null) m.authorName!,
                Fmt.dateTime(m.createdAt),
              ].join(' · '),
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

class _AssignDialog extends ConsumerWidget {
  const _AssignDialog();

  @override
  Widget build(BuildContext context, WidgetRef ref) => AlertDialog(
        title: const Text('Assign ticket'),
        content: SizedBox(
          width: 380,
          child: AsyncView(
            value: ref.watch(_agentsProvider),
            onRetry: () => ref.invalidate(_agentsProvider),
            builder: (agents) => agents.isEmpty
                ? const Text('Nobody can handle support tickets yet. Grant the Customer support role on the Admins page.')
                : Column(mainAxisSize: MainAxisSize.min, children: [
                    for (final a in agents)
                      ListTile(
                        title: Text(a.name),
                        subtitle: Text('${PlatformRole.tryParse(a.role)?.label ?? a.role} · ${a.activeTickets} active'),
                        onTap: () => Navigator.pop(context, a),
                      ),
                  ]),
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel'))],
      );
}

/// Null when cancelled; '' when left empty and not [required].
Future<String?> _askText(BuildContext context, String title, String label, {bool required = true}) {
  final c = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(controller: c, autofocus: true, maxLength: 500, decoration: InputDecoration(labelText: label)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            if (required && c.text.trim().isEmpty) return;
            Navigator.pop(ctx, c.text.trim());
          },
          child: const Text('OK'),
        ),
      ],
    ),
  ).whenComplete(c.dispose);
}
