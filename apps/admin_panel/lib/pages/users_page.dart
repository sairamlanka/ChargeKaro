import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../export/csv.dart';
import '../export/download.dart';
import '../shell.dart';

const _pageSize = 50;

typedef _Args = ({UserKind kind, String search, int page});

final _usersProvider = FutureProvider.autoDispose.family<AdminUserPage, _Args>(
  (ref, a) => ref.watch(adminRepositoryProvider).users(a.kind, search: a.search, limit: _pageSize, offset: a.page * _pageSize),
);

final userCountsProvider = FutureProvider.autoDispose<AdminUserCounts>((ref) => ref.watch(adminRepositoryProvider).userCounts());

final deletionRequestsProvider = FutureProvider.autoDispose<List<DeletionRequest>>(
  (ref) => ref.watch(adminRepositoryProvider).deletionRequests(),
);

final userDetailProvider = FutureProvider.autoDispose.family<AdminUserDetail, String>(
  (ref, id) => ref.watch(adminRepositoryProvider).user(id),
);

/// Everyone who uses ChargeKaro, in three tabs:
///  * Retailer: customers of the customer app.
///  * Power station: owners, managers and staff of charging businesses.
///  * Garage: owners and mechanics of roadside-assistance garages.
///
/// Reading needs users.read. Editing (users.manage) and export (users.export)
/// belong to platform admins, or to a staff member a platform admin granted
/// them to. The database enforces all three.
class UsersPage extends ConsumerStatefulWidget {
  const UsersPage({super.key, this.initialKind = UserKind.retail});

  final UserKind initialKind;

  @override
  ConsumerState<UsersPage> createState() => _UsersPageState();
}

class _UsersPageState extends ConsumerState<UsersPage> {
  late UserKind _kind = widget.initialKind;
  String _search = '';
  int _page = 0;
  bool _exporting = false;

  Future<void> _export() async {
    setState(() => _exporting = true);
    try {
      final kind = _kind;
      final search = _search;
      await runAction(context, () async {
        final rows = await ref.read(adminRepositoryProvider).exportUsers(kind, search: search.isEmpty ? null : search);
        final now = DateTime.now();
        final stamp = '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
        final saved = await downloadTextFile('chargekaro-users-${kind.wire}-$stamp.csv', usersCsv(kind, rows));
        if (!saved) throw const AppFailure(FailureKind.unknown, 'download_unavailable', 'Downloads work in the web admin panel.');
      }, success: 'Export downloaded. It is recorded in the audit log.');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final args = (kind: _kind, search: _search, page: _page);
    final data = ref.watch(_usersProvider(args));
    final counts = ref.watch(userCountsProvider).value;
    final canManage = can(ref, PlatformPermission.usersManage);
    final canExport = can(ref, PlatformPermission.usersExport);
    void refresh() {
      ref.invalidate(_usersProvider(args));
      ref.invalidate(userCountsProvider);
      ref.invalidate(deletionRequestsProvider);
    }

    return RequiresPermission(
      PlatformPermission.usersRead,
      child: DefaultTabController(
        length: UserKind.values.length,
        initialIndex: UserKind.values.indexOf(_kind),
        child: PageFrame(
          title: 'Users',
          scroll: false,
          actions: [
            SizedBox(
              width: 260,
              child: TextField(
                decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Name, phone, email, business'),
                onSubmitted: (v) => setState(() {
                  _search = v.trim();
                  _page = 0;
                }),
              ),
            ),
            Tooltip(
              message: canExport ? 'Download this tab as CSV' : 'Only a platform admin can export user data',
              child: OutlinedButton.icon(
                onPressed: canExport && !_exporting ? _export : null,
                icon: _exporting
                    ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : Icon(canExport ? Icons.download_rounded : Icons.lock_outline),
                label: const Text('Export CSV'),
              ),
            ),
            IconButton(tooltip: 'Refresh', onPressed: refresh, icon: const Icon(Icons.refresh)),
          ],
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!canManage)
                const Padding(
                  padding: EdgeInsets.only(bottom: 8),
                  child: _Notice(
                    icon: Icons.visibility_outlined,
                    text: 'You have read-only access to user data. A platform admin can grant you edit or export rights.',
                  ),
                ),
              TabBar(
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                onTap: (i) => setState(() {
                  _kind = UserKind.values[i];
                  _page = 0;
                }),
                tabs: [
                  for (final k in UserKind.values)
                    Tab(
                      icon: Icon(switch (k) {
                        UserKind.retail => Icons.person_rounded,
                        UserKind.station => Icons.ev_station_rounded,
                        UserKind.garage => Icons.car_repair_rounded,
                      }),
                      text: counts == null ? k.label : '${k.label} (${counts.of(k)})',
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Expanded(
                child: RefreshIndicator(
                  onRefresh: () async => refresh(),
                  child: ListView(
                    children: [
                      if (_kind == UserKind.retail) _DeletionRequests(canManage: canManage, onChanged: refresh),
                      AsyncView(
                        value: data,
                        onRetry: () => ref.invalidate(_usersProvider(args)),
                        builder: (page) => page.rows.isEmpty
                            ? EmptyState(
                                icon: Icons.person_search_outlined,
                                title: _search.isEmpty ? 'No ${_kind.label.toLowerCase()} users yet' : 'No users match',
                              )
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Card(
                                    child: Column(
                                      children: [
                                        for (final (i, u) in page.rows.indexed) ...[
                                          _UserTile(u),
                                          if (i < page.rows.length - 1) const Divider(height: 1),
                                        ],
                                      ],
                                    ),
                                  ),
                                  _Pager(page: _page, total: page.total, shown: page.rows.length, onPage: (p) => setState(() => _page = p)),
                                ],
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(color: t.colorScheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(12)),
      child: Row(
        children: [
          Icon(icon, size: 18, color: t.colorScheme.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: t.textTheme.bodyMedium)),
        ],
      ),
    );
  }
}

class _Pager extends StatelessWidget {
  const _Pager({required this.page, required this.total, required this.shown, required this.onPage});
  final int page;
  final int total;
  final int shown;
  final ValueChanged<int> onPage;

  @override
  Widget build(BuildContext context) {
    final first = page * _pageSize + 1;
    final last = page * _pageSize + shown;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Expanded(child: Text('$first–$last of $total', style: Theme.of(context).textTheme.labelLarge)),
          IconButton(tooltip: 'Previous', onPressed: page > 0 ? () => onPage(page - 1) : null, icon: const Icon(Icons.chevron_left)),
          IconButton(tooltip: 'Next', onPressed: last < total ? () => onPage(page + 1) : null, icon: const Icon(Icons.chevron_right)),
        ],
      ),
    );
  }
}

class _UserTile extends StatelessWidget {
  const _UserTile(this.u);
  final AdminUserRow u;

  @override
  Widget build(BuildContext context) {
    final contact = [u.phone, u.email].whereType<String>().join(' · ');
    final details = u.kind == UserKind.retail
        ? [
            'joined ${Fmt.date(u.createdAt)}',
            '${u.bookingsTotal} booking${u.bookingsTotal == 1 ? '' : 's'}',
            if (u.lastBookingAt != null) 'last ${Fmt.date(u.lastBookingAt!)}',
            if (u.assistanceTotal > 0) '${u.assistanceTotal} roadside',
          ]
        : [
            u.businessName ?? 'Business',
            if (u.kind == UserKind.station && u.stationCount > 0) '${u.stationCount} station${u.stationCount == 1 ? '' : 's'}',
            if (u.kind == UserKind.garage && u.garageCount > 0) '${u.garageCount} garage${u.garageCount == 1 ? '' : 's'}',
          ];
    final chips = [
      if (u.role != null) StatusChip(u.role!.label, tone: StatusTone.info),
      if (u.memberId != null && !u.memberActive) const StatusChip('Access revoked', tone: StatusTone.danger),
      if (u.businessStatus != null && u.businessStatus != BusinessStatus.active) StatusChip.business(u.businessStatus!),
      if (u.deletionRequestedAt != null) const StatusChip('Deletion requested', tone: StatusTone.warning),
      if (u.isDeleted) const StatusChip('Deleted', tone: StatusTone.neutral),
    ];
    return ListTile(
      leading: CircleAvatar(child: Text(u.displayName.isEmpty ? '?' : u.displayName[0].toUpperCase())),
      title: Text(u.displayName, overflow: TextOverflow.ellipsis),
      // Chips sit under the text: as a trailing widget they took the whole
      // row on phones and squeezed the email into one character per line.
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text([if (contact.isNotEmpty) contact, details.join(' · ')].join('\n')),
          if (chips.isNotEmpty) ...[const SizedBox(height: 6), Wrap(spacing: 6, runSpacing: 6, children: chips)],
        ],
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => context.go('/users/${u.userId}'),
    );
  }
}

/// Pending account deletion requests from customers (Retailer tab).
class _DeletionRequests extends ConsumerWidget {
  const _DeletionRequests({required this.canManage, required this.onChanged});
  final bool canManage;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = ref.watch(deletionRequestsProvider).value ?? const <DeletionRequest>[];
    if (list.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: SectionCard(
        title: 'Account deletion requests (${list.length})',
        child: Column(
          children: [
            for (final d in list)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(d.fullName ?? d.email ?? d.phone ?? 'Customer'),
                subtitle: Text(
                  [
                    'requested ${Fmt.relative(d.createdAt)}',
                    if (d.reason != null) '“${d.reason}”',
                    if (d.activeBookings > 0) '${d.activeBookings} active booking${d.activeBookings == 1 ? '' : 's'}',
                  ].join(' · '),
                ),
                onTap: d.userId == null ? null : () => context.go('/users/${d.userId}'),
                trailing: canManage
                    ? DeletionDecisionButtons(request: d, onDone: onChanged)
                    : const StatusChip('Pending', tone: StatusTone.warning),
              ),
          ],
        ),
      ),
    );
  }
}

/// Approve / reject buttons for a deletion request. Platform admins only
/// (users.manage); the database refuses everyone else.
class DeletionDecisionButtons extends ConsumerWidget {
  const DeletionDecisionButtons({super.key, required this.request, required this.onDone});
  final DeletionRequest request;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.read(adminRepositoryProvider);
    return Wrap(
      spacing: 4,
      children: [
        IconButton(
          tooltip: 'Approve deletion',
          icon: const Icon(Icons.check),
          onPressed: request.activeBookings > 0
              ? null
              : () async {
                  final note = await confirmWithReason(
                    context,
                    title: 'Approve account deletion',
                    message:
                        'The customer\'s name, phone and email are removed and the account is marked deleted. '
                        'Past bookings stay for finance records without personal details. This cannot be undone.',
                    confirmLabel: 'Delete account',
                    reasonLabel: 'Note',
                    minReasonLength: 3,
                    destructive: true,
                  );
                  if (note == null || !context.mounted) return;
                  if (await runAction(
                    context,
                    () => repo.decideDeletion(request.id, approve: true, note: note),
                    success: 'Account deleted.',
                  )) {
                    onDone();
                  }
                },
        ),
        IconButton(
          tooltip: 'Reject request',
          icon: const Icon(Icons.close),
          onPressed: () async {
            final note = await confirmWithReason(
              context,
              title: 'Reject deletion request',
              message: 'The customer keeps the account and is told why.',
              confirmLabel: 'Reject',
              reasonLabel: 'Reason shown to the customer',
              minReasonLength: 3,
            );
            if (note == null || !context.mounted) return;
            if (await runAction(context, () => repo.decideDeletion(request.id, approve: false, note: note), success: 'Request rejected.')) {
              onDone();
            }
          },
        ),
      ],
    );
  }
}

/// One person: profile, business access, bookings and deletion requests.
class UserDetailPage extends ConsumerWidget {
  const UserDetailPage({super.key, required this.id});
  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(userDetailProvider(id));
    final canManage = can(ref, PlatformPermission.usersManage);
    final repo = ref.read(adminRepositoryProvider);
    void refresh() {
      ref.invalidate(userDetailProvider(id));
      ref.invalidate(userCountsProvider);
      ref.invalidate(deletionRequestsProvider);
    }

    return RequiresPermission(
      PlatformPermission.usersRead,
      child: PageFrame(
        title: data.value?.fullName ?? 'User',
        actions: [
          TextButton.icon(onPressed: () => context.go('/users'), icon: const Icon(Icons.arrow_back), label: const Text('All users')),
          IconButton(tooltip: 'Refresh', onPressed: refresh, icon: const Icon(Icons.refresh)),
        ],
        child: AsyncView(
          value: data,
          onRetry: refresh,
          builder: (u) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SectionCard(
                title: 'Profile',
                trailing: canManage && u.platformRole == null && u.deletedAt == null
                    ? TextButton.icon(
                        icon: const Icon(Icons.edit_outlined),
                        label: const Text('Edit name'),
                        onPressed: () async {
                          final r = await showDialog<(String, String)>(
                            context: context,
                            builder: (_) => _EditNameDialog(current: u.fullName),
                          );
                          if (r == null || !context.mounted) return;
                          if (await runAction(context, () => repo.updateUserName(u.userId, r.$1, r.$2), success: 'Name updated.')) {
                            refresh();
                          }
                        },
                      )
                    : null,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    KeyValue('Name', u.fullName),
                    KeyValue('Phone', u.phone),
                    KeyValue('Email', u.email),
                    if (u.receiptEmail != null) KeyValue('Receipt email', u.receiptEmail),
                    KeyValue('Joined', Fmt.dateTime(u.createdAt)),
                    if (u.platformRole != null) KeyValue('Platform role', u.platformRole!.label),
                    if (u.deletedAt != null) KeyValue('Deleted', Fmt.dateTime(u.deletedAt!)),
                    if (canManage && u.deletedAt == null) ...[
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        icon: const Icon(Icons.phonelink_erase_rounded),
                        label: const Text('Reset two-step sign-in'),
                        onPressed: () async {
                          final reason = await showDialog<String>(context: context, builder: (_) => const _ResetMfaDialog());
                          if (reason == null || !context.mounted) return;
                          await runAction(
                            context,
                            () => ref.read(securityRepositoryProvider).resetMfa(u.userId, reason),
                            success: 'Two-step sign-in reset. They will set it up again at their next sign-in.',
                          );
                        },
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 16),
              if (u.memberships.isNotEmpty) ...[
                SectionCard(
                  title: 'Business access',
                  child: Column(
                    children: [
                      for (final m in u.memberships)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text('${m.businessName} · ${m.role.label}'),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                [
                                  m.capabilities.map((c) => c.label).join(' + '),
                                  if (m.stations.isNotEmpty) 'Stations: ${m.stations.join(', ')}',
                                  if (m.garages.isNotEmpty) 'Garages: ${m.garages.join(', ')}',
                                  if (m.memberSince != null) 'since ${Fmt.date(m.memberSince!)}',
                                ].where((s) => s.isNotEmpty).join('\n'),
                              ),
                              const SizedBox(height: 6),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  if (m.businessStatus != BusinessStatus.active) StatusChip.business(m.businessStatus),
                                  StatusChip(m.active ? 'Active' : 'Revoked', tone: m.active ? StatusTone.success : StatusTone.danger),
                                  if (canManage && m.role != BusinessMemberRole.owner)
                                    TextButton(
                                      onPressed: () async {
                                        final reason = await confirmWithReason(
                                          context,
                                          title: m.active ? 'Revoke business access' : 'Restore business access',
                                          message: m.active
                                              ? '${u.fullName ?? 'This person'} can no longer use ${m.businessName} in the business app.'
                                              : '${u.fullName ?? 'This person'} can use ${m.businessName} in the business app again.',
                                          confirmLabel: m.active ? 'Revoke' : 'Restore',
                                          reasonLabel: 'Reason',
                                          minReasonLength: 3,
                                          destructive: m.active,
                                        );
                                        if (reason == null || !context.mounted) return;
                                        if (await runAction(
                                          context,
                                          () => repo.setMemberActive(m.memberId, active: !m.active, reason: reason),
                                          success: m.active ? 'Access revoked.' : 'Access restored.',
                                        )) {
                                          refresh();
                                        }
                                      },
                                      child: Text(m.active ? 'Revoke' : 'Restore'),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
              ],
              SectionCard(
                title: 'Bookings',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        StatusChip('${u.bookingsTotal} total'),
                        StatusChip('${u.bookingsCompleted} completed', tone: StatusTone.success),
                        StatusChip('${u.bookingsCancelled} cancelled', tone: StatusTone.warning),
                        StatusChip('${u.bookingsNoShow} no-show', tone: StatusTone.danger),
                        if (u.assistanceTotal > 0) StatusChip('${u.assistanceTotal} roadside requests', tone: StatusTone.info),
                      ],
                    ),
                    if (u.recentBookings.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      for (final b in u.recentBookings)
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text('${b.reference} · ${b.stationName}'),
                          subtitle: Text(Fmt.dateTime(b.slotStart)),
                          trailing: StatusChip.booking(b.status),
                        ),
                    ],
                  ],
                ),
              ),
              if (u.deletionRequests.isNotEmpty) ...[
                const SizedBox(height: 16),
                SectionCard(
                  title: 'Account deletion requests',
                  child: Column(
                    children: [
                      for (final d in u.deletionRequests)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text('${d.statusLabel} · requested ${Fmt.date(d.createdAt)}'),
                          subtitle: d.reason == null ? null : Text(d.reason!),
                          trailing: d.status == 'pending' && canManage
                              ? DeletionDecisionButtons(
                                  request: DeletionRequest(
                                    id: d.id,
                                    status: d.status,
                                    createdAt: d.createdAt,
                                    activeBookings: u.recentBookings
                                        .where(
                                          (b) => const {
                                            BookingStatus.paymentPending,
                                            BookingStatus.confirmed,
                                            BookingStatus.arrived,
                                            BookingStatus.inProgress,
                                          }.contains(b.status),
                                        )
                                        .length,
                                  ),
                                  onDone: refresh,
                                )
                              : StatusChip(
                                  d.statusLabel,
                                  tone: switch (d.status) {
                                    'completed' => StatusTone.neutral,
                                    'cancelled' => StatusTone.info,
                                    _ => StatusTone.warning,
                                  },
                                ),
                        ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _EditNameDialog extends StatefulWidget {
  const _EditNameDialog({this.current});
  final String? current;

  @override
  State<_EditNameDialog> createState() => _EditNameDialogState();
}

class _EditNameDialogState extends State<_EditNameDialog> {
  late final _name = TextEditingController(text: widget.current);
  final _reason = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ok = _name.text.trim().isNotEmpty && _name.text.trim().length <= 120 && _reason.text.trim().length >= 3;
    return AlertDialog(
      title: const Text('Edit name'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _name,
              decoration: const InputDecoration(labelText: 'Full name'),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _reason,
              decoration: const InputDecoration(labelText: 'Reason (kept in the audit log)'),
              onChanged: (_) => setState(() {}),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: ok ? () => Navigator.pop(context, (_name.text.trim(), _reason.text.trim())) : null,
          child: const Text('Save'),
        ),
      ],
    );
  }
}

class _ResetMfaDialog extends StatefulWidget {
  const _ResetMfaDialog();

  @override
  State<_ResetMfaDialog> createState() => _ResetMfaDialogState();
}

class _ResetMfaDialogState extends State<_ResetMfaDialog> {
  final _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ok = _reason.text.trim().length >= 3;
    return AlertDialog(
      title: const Text('Reset two-step sign-in?'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Use this only when the person lost their phone and you have confirmed who they are. '
                'Their authenticator is removed and they set up a new one at their next sign-in.'),
            const SizedBox(height: 12),
            TextField(
              controller: _reason,
              decoration: const InputDecoration(labelText: 'Reason (kept in the audit log)'),
              onChanged: (_) => setState(() {}),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: ok ? () => Navigator.pop(context, _reason.text.trim()) : null, child: const Text('Reset')),
      ],
    );
  }
}
