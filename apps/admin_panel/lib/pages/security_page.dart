import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../shell.dart';

typedef _EventArgs = ({String? kind, String? severity, bool unreviewed});

final _overviewProvider = FutureProvider.autoDispose<SecurityOverview>((ref) => ref.watch(securityRepositoryProvider).overview());
final _eventsProvider = FutureProvider.autoDispose.family<List<SecurityEvent>, _EventArgs>(
  (ref, a) => ref.watch(securityRepositoryProvider).events(kind: a.kind, severity: a.severity, unreviewedOnly: a.unreviewed, limit: 200),
);
final _blocksProvider = FutureProvider.autoDispose.family<List<SecurityBlock>, bool>(
  (ref, activeOnly) => ref.watch(securityRepositoryProvider).blocks(activeOnly: activeOnly),
);
final _attemptsProvider = FutureProvider.autoDispose.family<List<LoginAttempt>, ({String email, bool failedOnly})>(
  (ref, a) => ref.watch(securityRepositoryProvider).loginAttempts(email: a.email, failedOnly: a.failedOnly, limit: 200),
);

/// Event groups for the filter chips: label -> kind prefix.
const _groups = <String, String?>{
  'All': null,
  'Sign-in': 'login',
  'OTP / sign-up': 'otp',
  'Scraping': 'scraping',
  'Payments': 'payment',
  'Replay': 'replay',
  'Devices': 'device',
  'Rate limits': 'rate_limit',
};

/// Suspicious activity: what the platform logged or blocked (OTP and
/// sign-up bombing, failed sign-ins and lockouts, new devices, scraping,
/// replayed requests, payment tampering, rooted devices), the active blocks,
/// and recent admin/business sign-ins.
class SecurityPage extends ConsumerStatefulWidget {
  const SecurityPage({super.key});

  @override
  ConsumerState<SecurityPage> createState() => _SecurityPageState();
}

class _SecurityPageState extends ConsumerState<SecurityPage> {
  @override
  Widget build(BuildContext context) {
    final canManage = ref.watch(platformAccessProvider).value?.can(PlatformPermission.securityManage) ?? false;
    return RequiresPermission(
      PlatformPermission.securityRead,
      child: DefaultTabController(
        length: 3,
        child: PageFrame(
          title: 'Suspicious activity',
          scroll: false,
          actions: [
            if (canManage)
              FilledButton.tonalIcon(
                onPressed: () => _blockDialog(context),
                icon: const Icon(Icons.block_rounded),
                label: const Text('Block'),
              ),
            if (canManage) _MfaSwitch(),
            IconButton(
              tooltip: 'Refresh',
              onPressed: () {
                ref.invalidate(_overviewProvider);
                ref.invalidate(_eventsProvider);
                ref.invalidate(_blocksProvider);
                ref.invalidate(_attemptsProvider);
              },
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const _OverviewTiles(),
              const TabBar(isScrollable: true, tabs: [Tab(text: 'Events'), Tab(text: 'Blocked'), Tab(text: 'Sign-ins')]),
              Expanded(
                child: TabBarView(children: [
                  _EventsTab(canManage: canManage),
                  _BlocksTab(canManage: canManage),
                  const _AttemptsTab(),
                ]),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _blockDialog(BuildContext context, {String? kind, String? value}) async {
    final done = await showDialog<bool>(context: context, builder: (_) => _BlockDialog(kind: kind, value: value));
    if (done == true) {
      ref.invalidate(_blocksProvider);
      ref.invalidate(_overviewProvider);
    }
  }
}

class _OverviewTiles extends ConsumerWidget {
  const _OverviewTiles();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final o = ref.watch(_overviewProvider).value;
    final gutter = MediaQuery.sizeOf(context).width < 600 ? 16.0 : 24.0;
    Widget tile(String label, int value, IconData icon, Color color) => SizedBox(
          width: 190,
          child: MetricTile(label: label, value: '$value', icon: icon, accent: color),
        );
    return Padding(
      padding: EdgeInsets.fromLTRB(gutter, 0, gutter, 12),
      child: Wrap(spacing: 12, runSpacing: 12, children: [
        tile('Critical, not reviewed', o?.criticalOpen ?? 0, Icons.gpp_maybe_rounded, Colors.red),
        tile('Not reviewed', o?.unreviewed ?? 0, Icons.visibility_rounded, Brand.amber),
        tile('Active blocks', o?.activeBlocks ?? 0, Icons.block_rounded, Brand.ocean),
        tile('Failed sign-ins (24 h)', o?.failedLogins24h ?? 0, Icons.lock_clock_rounded, Brand.greenDeep),
      ]),
    );
  }
}

class _EventsTab extends ConsumerStatefulWidget {
  const _EventsTab({required this.canManage});
  final bool canManage;

  @override
  ConsumerState<_EventsTab> createState() => _EventsTabState();
}

class _EventsTabState extends ConsumerState<_EventsTab> {
  String? _kind;
  String? _severity;
  bool _unreviewed = false;

  @override
  Widget build(BuildContext context) {
    final args = (kind: _kind, severity: _severity, unreviewed: _unreviewed);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            for (final g in _groups.entries)
              ChoiceChip(label: Text(g.key), selected: _kind == g.value, onSelected: (_) => setState(() => _kind = g.value)),
            const SizedBox(width: 12),
            DropdownButton<String?>(
              value: _severity,
              hint: const Text('Any severity'),
              items: const [
                DropdownMenuItem(value: null, child: Text('Any severity')),
                DropdownMenuItem(value: 'critical', child: Text('Critical')),
                DropdownMenuItem(value: 'warning', child: Text('Warning')),
                DropdownMenuItem(value: 'info', child: Text('Info')),
              ],
              onChanged: (v) => setState(() => _severity = v),
            ),
            FilterChip(label: const Text('Not reviewed'), selected: _unreviewed, onSelected: (v) => setState(() => _unreviewed = v)),
          ]),
        ),
        Expanded(
          child: AsyncView(
            value: ref.watch(_eventsProvider(args)),
            onRetry: () => ref.invalidate(_eventsProvider(args)),
            builder: (list) => list.isEmpty
                ? const EmptyState(icon: Icons.shield_rounded, title: 'Nothing suspicious', message: 'Events appear here when something is logged or blocked.')
                : ListView.separated(
                    itemCount: list.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (_, i) => _EventTile(event: list[i], canManage: widget.canManage),
                  ),
          ),
        ),
      ],
    );
  }
}

class _EventTile extends ConsumerWidget {
  const _EventTile({required this.event, required this.canManage});
  final SecurityEvent event;
  final bool canManage;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final e = event;
    final color = switch (e.severity) { 'critical' => Colors.red, 'warning' => Brand.amber, _ => Colors.blueGrey };
    final who = [
      if (e.subject != null) e.subject!,
      if (e.userName != null) e.userName!,
      if (e.ip != null) 'IP ${e.ip}',
      if (e.app != null) '${e.app} app',
    ].join(' · ');
    return ExpansionTile(
      leading: Icon(e.isCritical ? Icons.gpp_bad_rounded : Icons.report_gmailerrorred_rounded, color: color),
      title: Text('${e.title}${e.occurrences > 1 ? '  ×${e.occurrences}' : ''}',
          style: TextStyle(fontWeight: e.reviewed ? FontWeight.w400 : FontWeight.w700)),
      subtitle: Text([Fmt.dateTime(e.lastSeenAt), _actionLabel(e.actionTaken), if (who.isNotEmpty) who].join(' · ')),
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        KeyValue('First seen', Fmt.dateTime(e.firstSeenAt)),
        KeyValue('Last seen', Fmt.dateTime(e.lastSeenAt)),
        if (e.deviceId != null) KeyValue('Device', e.deviceId!),
        if (e.details.isNotEmpty) KeyValue('Details', e.details.entries.map((x) => '${x.key}: ${x.value}').join(', ')),
        if (e.reviewed) KeyValue('Reviewed', Fmt.dateTime(e.reviewedAt!)),
        if (canManage)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Wrap(spacing: 8, runSpacing: 8, children: [
              if (!e.reviewed)
                OutlinedButton.icon(
                  onPressed: () async {
                    await ref.read(securityRepositoryProvider).markReviewed(e.id);
                    ref.invalidate(_eventsProvider);
                    ref.invalidate(_overviewProvider);
                  },
                  icon: const Icon(Icons.done_rounded),
                  label: const Text('Mark reviewed'),
                ),
              if (e.ip != null) _QuickBlock(kind: 'ip', value: e.ip!, label: 'Block IP'),
              if (e.userId != null) _QuickBlock(kind: 'user', value: e.userId!, label: 'Block user'),
              if (e.deviceId != null) _QuickBlock(kind: 'device', value: e.deviceId!, label: 'Block device'),
            ]),
          ),
      ],
    );
  }

  static String _actionLabel(String a) => switch (a) {
        'blocked' => 'Blocked',
        'locked' => 'Account locked',
        'captcha' => 'Captcha asked',
        'alerted' => 'Alert sent',
        _ => 'Logged',
      };
}

class _QuickBlock extends ConsumerWidget {
  const _QuickBlock({required this.kind, required this.value, required this.label});
  final String kind;
  final String value;
  final String label;

  @override
  Widget build(BuildContext context, WidgetRef ref) => OutlinedButton.icon(
        onPressed: () async {
          final done = await showDialog<bool>(context: context, builder: (_) => _BlockDialog(kind: kind, value: value));
          if (done == true) {
            ref.invalidate(_blocksProvider);
            ref.invalidate(_overviewProvider);
          }
        },
        icon: const Icon(Icons.block_rounded),
        label: Text(label),
      );
}

class _BlocksTab extends ConsumerStatefulWidget {
  const _BlocksTab({required this.canManage});
  final bool canManage;

  @override
  ConsumerState<_BlocksTab> createState() => _BlocksTabState();
}

class _BlocksTabState extends ConsumerState<_BlocksTab> {
  bool _activeOnly = true;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(children: [
              FilterChip(label: const Text('Active only'), selected: _activeOnly, onSelected: (v) => setState(() => _activeOnly = v)),
            ]),
          ),
          Expanded(
            child: AsyncView(
              value: ref.watch(_blocksProvider(_activeOnly)),
              onRetry: () => ref.invalidate(_blocksProvider(_activeOnly)),
              builder: (list) => list.isEmpty
                  ? const EmptyState(icon: Icons.check_circle_outline_rounded, title: 'Nothing is blocked')
                  : ListView.separated(
                      itemCount: list.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (_, i) {
                        final b = list[i];
                        return ListTile(
                          leading: Icon(b.active ? Icons.block_rounded : Icons.history_rounded, color: b.active ? Colors.red : null),
                          title: Text('${_kindLabel(b.kind)}: ${b.value}'),
                          subtitle: Text([
                            b.reason,
                            b.automatic ? 'automatic' : 'by ${b.createdByName ?? 'admin'}',
                            'since ${Fmt.dateTime(b.createdAt)}',
                            if (b.expiresAt != null) 'until ${Fmt.dateTime(b.expiresAt!)}' else 'until unblocked',
                            if (b.liftedAt != null) 'lifted ${Fmt.dateTime(b.liftedAt!)}',
                          ].join(' · ')),
                          trailing: widget.canManage && b.active
                              ? TextButton(
                                  onPressed: () async {
                                    final ok = await confirm(context,
                                        title: 'Unblock?', message: '${_kindLabel(b.kind)} ${b.value} can use ChargeKaro again.', confirmLabel: 'Unblock');
                                    if (!ok) return;
                                    await ref.read(securityRepositoryProvider).unblock(b.id);
                                    ref.invalidate(_blocksProvider);
                                    ref.invalidate(_overviewProvider);
                                  },
                                  child: const Text('Unblock'),
                                )
                              : null,
                        );
                      },
                    ),
            ),
          ),
        ],
      );
}

String _kindLabel(String k) => switch (k) {
      'ip' => 'IP',
      'phone' => 'Phone',
      'email' => 'Email',
      'user' => 'User',
      'device' => 'Device',
      _ => k,
    };

class _AttemptsTab extends ConsumerStatefulWidget {
  const _AttemptsTab();

  @override
  ConsumerState<_AttemptsTab> createState() => _AttemptsTabState();
}

class _AttemptsTabState extends ConsumerState<_AttemptsTab> {
  String _email = '';
  bool _failedOnly = false;

  @override
  Widget build(BuildContext context) {
    final args = (email: _email, failedOnly: _failedOnly);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            SizedBox(
              width: 260,
              child: TextField(
                decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Email'),
                onSubmitted: (v) => setState(() => _email = v.trim()),
              ),
            ),
            FilterChip(label: const Text('Failed only'), selected: _failedOnly, onSelected: (v) => setState(() => _failedOnly = v)),
          ]),
        ),
        Expanded(
          child: AsyncView(
            value: ref.watch(_attemptsProvider(args)),
            onRetry: () => ref.invalidate(_attemptsProvider(args)),
            builder: (list) => list.isEmpty
                ? const EmptyState(icon: Icons.login_rounded, title: 'No sign-ins yet', message: 'Admin and business app sign-ins appear here.')
                : ListView.separated(
                    itemCount: list.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (_, i) {
                      final a = list[i];
                      return ListTile(
                        dense: true,
                        leading: Icon(a.success ? Icons.check_circle_rounded : Icons.cancel_rounded, color: a.success ? Brand.green : Colors.red),
                        title: Text(a.email),
                        subtitle: Text([
                          Fmt.dateTime(a.createdAt),
                          if (a.app != null) '${a.app} app',
                          if (a.ip != null) 'IP ${a.ip}',
                          if (!a.success && a.reason != null) a.reason!.replaceAll('_', ' '),
                        ].join(' · ')),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }
}

class _BlockDialog extends ConsumerStatefulWidget {
  const _BlockDialog({this.kind, this.value});
  final String? kind;
  final String? value;

  @override
  ConsumerState<_BlockDialog> createState() => _BlockDialogState();
}

class _BlockDialogState extends ConsumerState<_BlockDialog> {
  late String _kind = widget.kind ?? 'ip';
  late final _value = TextEditingController(text: widget.value ?? '');
  final _reason = TextEditingController();
  int? _hours = 24;
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _value.dispose();
    _reason.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(securityRepositoryProvider).block(kind: _kind, value: _value.text, reason: _reason.text, hours: _hours);
      if (mounted) Navigator.pop(context, true);
    } on AppFailure catch (f) {
      if (mounted) setState(() => _error = f.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Block'),
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            DropdownButtonFormField<String>(
              initialValue: _kind,
              decoration: const InputDecoration(labelText: 'What to block'),
              items: const [
                DropdownMenuItem(value: 'ip', child: Text('IP address')),
                DropdownMenuItem(value: 'phone', child: Text('Phone number (+91...)')),
                DropdownMenuItem(value: 'email', child: Text('Email')),
                DropdownMenuItem(value: 'user', child: Text('User (account id)')),
                DropdownMenuItem(value: 'device', child: Text('Device id')),
              ],
              onChanged: (v) => setState(() => _kind = v ?? 'ip'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _value,
              decoration: const InputDecoration(labelText: 'Value'),
              inputFormatters: [LengthLimitingTextInputFormatter(200)],
            ),
            const SizedBox(height: 8),
            TextField(controller: _reason, decoration: const InputDecoration(labelText: 'Reason (kept in the audit log)')),
            const SizedBox(height: 8),
            DropdownButtonFormField<int?>(
              initialValue: _hours,
              decoration: const InputDecoration(labelText: 'For how long'),
              items: const [
                DropdownMenuItem(value: 1, child: Text('1 hour')),
                DropdownMenuItem(value: 24, child: Text('24 hours')),
                DropdownMenuItem(value: 168, child: Text('7 days')),
                DropdownMenuItem(value: 720, child: Text('30 days')),
                DropdownMenuItem(value: null, child: Text('Until I unblock')),
              ],
              onChanged: (v) => setState(() => _hours = v),
            ),
            if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: const TextStyle(color: Colors.red))),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: _busy ? null : _save, child: const Text('Block')),
        ],
      );
}

/// "Everyone must use two-step sign-in" switch (settings.manage, from an
/// aal2 session). Off until every admin and owner has set it up.
class _MfaSwitch extends ConsumerStatefulWidget {
  @override
  ConsumerState<_MfaSwitch> createState() => _MfaSwitchState();
}

class _MfaSwitchState extends ConsumerState<_MfaSwitch> {
  bool? _on;

  @override
  void initState() {
    super.initState();
    ref.read(authRepositoryProvider).securityRequirements().then((r) {
      if (mounted) setState(() => _on = r.requiredGlobally);
    }).catchError((_) {});
  }

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        const Text('Enforce 2-step for all'),
        Switch(
          value: _on ?? false,
          onChanged: _on == null
              ? null
              : (v) async {
                  final ok = await confirm(
                    context,
                    title: v ? 'Require two-step sign-in?' : 'Stop requiring two-step sign-in?',
                    message: v
                        ? 'Admins and business owners without an authenticator will be asked to set one up before they can do anything.'
                        : 'Only people who already set up an authenticator will be asked for a code.',
                    confirmLabel: v ? 'Require' : 'Stop requiring',
                  );
                  if (!ok || !context.mounted) return;
                  try {
                    await ref.read(securityRepositoryProvider).setMfaRequired(v);
                    setState(() => _on = v);
                  } on AppFailure catch (f) {
                    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(f.message)));
                  }
                },
        ),
      ]);
}
