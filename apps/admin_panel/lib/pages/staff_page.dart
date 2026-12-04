import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:shared_validation/shared_validation.dart';

import '../shell.dart';

final _staffProvider = FutureProvider.autoDispose<List<StaffMember>>((ref) => ref.watch(adminRepositoryProvider).staff());
final _permissionsProvider = FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) => ref.watch(adminRepositoryProvider).permissions());

/// Platform staff management. Granting needs an existing account: people
/// sign up normally, then a platform admin or super admin promotes them here.
/// There is no public admin registration.
///
/// Only a platform admin can manage platform admins, change a super admin's
/// permissions, or grant a "platform admin only" permission (user edits and
/// export). The database enforces the same rules.
class StaffPage extends ConsumerWidget {
  const StaffPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final me = ref.watch(sessionUserIdProvider).value;
    final iAmPlatformAdmin = ref.watch(platformAccessProvider).value?.isPlatformAdmin ?? false;
    final myRole = ref.watch(platformAccessProvider).value?.role;
    bool canChange(StaffMember s) => switch (s.role) {
          PlatformRole.platformAdmin => iAmPlatformAdmin,
          PlatformRole.superAdmin => iAmPlatformAdmin || myRole == PlatformRole.superAdmin,
          _ => true,
        };
    final perms = ref.watch(_permissionsProvider).value ?? const [];
    final descriptions = {for (final p in perms) p['code'] as String: p['description'] as String?};
    return RequiresPermission(
      PlatformPermission.adminsManage,
      child: PageFrame(
        title: 'Admins',
        actions: [
          FilledButton.icon(
            key: const Key('add-admin'),
            icon: const Icon(Icons.person_add_alt),
            label: const Text('Add admin'),
            onPressed: () async {
              if (await showDialog<bool>(context: context, builder: (_) => const _GrantDialog()) == true) ref.invalidate(_staffProvider);
            },
          ),
        ],
        child: AsyncView(
          value: ref.watch(_staffProvider),
          onRetry: () => ref.invalidate(_staffProvider),
          builder: (list) {
            final active = list.where((s) => s.isActive).toList();
            final revoked = list.where((s) => !s.isActive).toList();
            Widget card(StaffMember s) => _AdminCard(
                  member: s,
                  isMe: s.userId == me,
                  descriptions: descriptions,
                  canEditAccess: s.userId != me &&
                      s.isActive &&
                      canChange(s) &&
                      s.role != PlatformRole.platformAdmin &&
                      (s.role != PlatformRole.superAdmin || iAmPlatformAdmin),
                  canRemove: s.userId != me && s.isActive && canChange(s),
                  onEditAccess: () async {
                    await showDialog<void>(context: context, builder: (_) => _OverridesDialog(member: s));
                    ref.invalidate(_staffProvider);
                  },
                  onRemove: () async {
                    final reason = await confirmWithReason(context,
                        title: 'Remove admin access',
                        message: '${s.fullName ?? s.email ?? 'This user'} loses admin access immediately. Their ChargeKaro account stays.',
                        confirmLabel: 'Remove',
                        reasonLabel: 'Reason',
                        destructive: true);
                    if (reason == null || !context.mounted) return;
                    if (await runAction(context, () => ref.read(adminRepositoryProvider).revokeRole(s.userId, reason))) {
                      ref.invalidate(_staffProvider);
                    }
                  },
                );
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _RoleCounts(members: active),
              const SizedBox(height: 12),
              for (final s in active) card(s),
              if (revoked.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text('Removed', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 8),
                for (final s in revoked) card(s),
              ],
            ]);
          },
        ),
      ),
    );
  }
}

/// Friendly words for permission codes; the database description is the
/// fallback.
const _permissionWords = {
  PlatformPermission.adminsManage: 'Manage admins',
  PlatformPermission.settingsManage: 'Change settings',
  PlatformPermission.auditRead: 'See audit log',
  PlatformPermission.businessesRead: 'See businesses and stations',
  PlatformPermission.businessesManage: 'Manage businesses',
  PlatformPermission.applicationsReview: 'Review applications',
  PlatformPermission.applicationsRequestInfo: 'Ask applicants for more info',
  PlatformPermission.applicationsDecide: 'Approve or reject applications',
  PlatformPermission.documentsReview: 'Review documents',
  PlatformPermission.documentTypesManage: 'Manage document types',
  PlatformPermission.stationsManage: 'Manage stations',
  PlatformPermission.stationsSuspend: 'Suspend stations',
  PlatformPermission.bookingsReadAll: 'See all bookings',
  PlatformPermission.bookingsOverride: 'Change bookings',
  PlatformPermission.bookingsSupportNotes: 'Add booking notes',
  PlatformPermission.reportsOperational: 'See dashboard figures',
  PlatformPermission.financeRead: 'See finance',
  PlatformPermission.financeExpensesWrite: 'Add expenses',
  PlatformPermission.financeExpensesApprove: 'Approve expenses',
  PlatformPermission.financeRefundsIssue: 'Issue refunds and payouts',
  PlatformPermission.financeSettingsManage: 'Manage revenue streams',
  PlatformPermission.notificationsBroadcast: 'Send notifications',
  PlatformPermission.locationsManage: 'Approve new places',
  PlatformPermission.connectorsManage: 'Manage connector types',
  PlatformPermission.vehiclesManage: 'Manage car list',
  PlatformPermission.garagesManage: 'Verify garages',
  PlatformPermission.assistanceReadAll: 'See roadside requests',
  PlatformPermission.assistanceOverride: 'Change roadside requests',
  PlatformPermission.usersRead: 'See users',
  PlatformPermission.usersManage: 'Edit users',
  PlatformPermission.usersExport: 'Export user data',
  PlatformPermission.securityRead: 'See suspicious activity',
  PlatformPermission.securityManage: 'Act on suspicious activity',
  PlatformPermission.supportRead: 'See support tickets',
  PlatformPermission.supportHandle: 'Answer support tickets',
  PlatformPermission.supportManage: 'Manage support',
};

String permissionLabel(String code, [Map<String, String?> descriptions = const {}]) =>
    _permissionWords[code] ?? descriptions[code] ?? code;

String _roleSummary(PlatformRole r) => switch (r) {
      PlatformRole.platformAdmin => 'Can do everything.',
      PlatformRole.superAdmin => 'Everything except editing and exporting user data, unless you allow it.',
      PlatformRole.admin => 'Day-to-day work: stations, bookings, garages and requests.',
      PlatformRole.complianceReviewer => 'Reviews applications and documents.',
      PlatformRole.customerSupport => 'Only the Support page: tickets and replies.',
    };

Color _roleColor(PlatformRole r, ColorScheme c) => switch (r) {
      PlatformRole.platformAdmin => c.primary,
      PlatformRole.superAdmin => c.tertiary,
      PlatformRole.admin => c.secondary,
      PlatformRole.complianceReviewer => Brand.amber,
      PlatformRole.customerSupport => c.outline,
    };

class _RoleCounts extends StatelessWidget {
  const _RoleCounts({required this.members});
  final List<StaffMember> members;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Wrap(spacing: 8, runSpacing: 8, children: [
      for (final r in PlatformRole.values)
        if (members.any((m) => m.role == r))
          Chip(
            visualDensity: VisualDensity.compact,
            label: Text('${r.label}: ${members.where((m) => m.role == r).length}', style: t.textTheme.labelMedium),
          ),
    ]);
  }
}

/// One admin: name, email, role and status each on their own line; extra
/// or removed permissions as plain-word chips; labelled buttons.
class _AdminCard extends StatelessWidget {
  const _AdminCard({
    required this.member,
    required this.isMe,
    required this.descriptions,
    required this.canEditAccess,
    required this.canRemove,
    required this.onEditAccess,
    required this.onRemove,
  });

  final StaffMember member;
  final bool isMe;
  final Map<String, String?> descriptions;
  final bool canEditAccess;
  final bool canRemove;
  final VoidCallback onEditAccess;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final s = member;
    final name = s.fullName?.trim().isNotEmpty == true ? s.fullName! : (s.email ?? 'Admin');
    final extra = s.overrides.entries.where((e) => e.value).map((e) => e.key).toList();
    final removed = s.overrides.entries.where((e) => !e.value).map((e) => e.key).toList();
    final muted = t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant);
    final roleColor = _roleColor(s.role, t.colorScheme);
    return Card(
      key: ValueKey('admin-${s.userId}'),
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            CircleAvatar(radius: 20, child: Text(name.characters.first.toUpperCase())),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(isMe ? '$name (you)' : name, style: t.textTheme.titleMedium),
                if (s.email != null && s.email != name) Text(s.email!, style: muted),
              ]),
            ),
          ]),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 6, children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(color: roleColor.withValues(alpha: .18), borderRadius: BorderRadius.circular(8)),
              child: Text(s.role.label, style: t.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700)),
            ),
            StatusChip(s.isActive ? 'Active' : 'Removed', tone: s.isActive ? StatusTone.success : StatusTone.neutral),
          ]),
          const SizedBox(height: 6),
          Text(_roleSummary(s.role), style: muted),
          if (extra.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text('Extra access', style: t.textTheme.labelSmall),
            const SizedBox(height: 4),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final c in extra) Chip(visualDensity: VisualDensity.compact, avatar: const Icon(Icons.add, size: 16), label: Text(permissionLabel(c, descriptions))),
            ]),
          ],
          if (removed.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text('Access taken away', style: t.textTheme.labelSmall),
            const SizedBox(height: 4),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final c in removed) Chip(visualDensity: VisualDensity.compact, avatar: const Icon(Icons.remove, size: 16), label: Text(permissionLabel(c, descriptions))),
            ]),
          ],
          if (canEditAccess || canRemove) ...[
            const SizedBox(height: 12),
            Row(children: [
              if (canEditAccess)
                Expanded(
                  child: OutlinedButton.icon(
                    key: ValueKey('edit-access-${s.userId}'),
                    onPressed: onEditAccess,
                    icon: const Icon(Icons.tune, size: 18),
                    label: const Text('Edit access'),
                  ),
                ),
              if (canEditAccess && canRemove) const SizedBox(width: 8),
              if (canRemove)
                Expanded(
                  child: OutlinedButton.icon(
                    key: ValueKey('remove-${s.userId}'),
                    style: OutlinedButton.styleFrom(foregroundColor: t.colorScheme.error),
                    onPressed: onRemove,
                    icon: const Icon(Icons.person_remove_outlined, size: 18),
                    label: const Text('Remove'),
                  ),
                ),
            ]),
          ],
        ]),
      ),
    );
  }
}

class _GrantDialog extends ConsumerStatefulWidget {
  const _GrantDialog();

  @override
  ConsumerState<_GrantDialog> createState() => _GrantDialogState();
}

class _GrantDialogState extends ConsumerState<_GrantDialog> {
  final _email = TextEditingController();
  PlatformRole _role = PlatformRole.complianceReviewer;

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Platform admins can grant any role; others cannot create platform or
    // super admins from the app.
    final iAmPlatformAdmin = ref.watch(platformAccessProvider).value?.isPlatformAdmin ?? false;
    final roles = PlatformRole.values
        .where((r) => iAmPlatformAdmin || (r != PlatformRole.superAdmin && r != PlatformRole.platformAdmin))
        .toList();
    return AlertDialog(
      title: const Text('Add admin'),
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(iAmPlatformAdmin
              ? 'The person must already have a ChargeKaro account. A super admin can read user data but cannot change or export it '
                  'unless you grant that permission afterwards.'
              : 'The person must already have a ChargeKaro account. Only a platform admin can make someone a super admin.'),
          const SizedBox(height: 12),
          TextField(controller: _email, decoration: const InputDecoration(labelText: 'Account email'), onChanged: (_) => setState(() {})),
          const SizedBox(height: 12),
          DropdownButtonFormField<PlatformRole>(
            initialValue: _role,
            decoration: const InputDecoration(labelText: 'Role'),
            items: [for (final r in roles) DropdownMenuItem(value: r, child: Text(r.label))],
            onChanged: (v) => setState(() => _role = v ?? _role),
          ),
          if (_role == PlatformRole.customerSupport)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('Sees only the Support page: the ticket queue, accepting tickets and replying to customers. '
                  'Customer phone and email are shown only on tickets they accepted.'),
            ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(
          onPressed: Validators.email(_email.text) != null
              ? null
              : () async {
                  final repo = ref.read(adminRepositoryProvider);
                  final ok = await runAction(context, () async {
                    final id = await repo.findUserIdByEmail(_email.text);
                    if (id == null) {
                      throw const AppFailure(FailureKind.notFound, 'user_not_found', 'No account exists with that email. Ask them to sign up first.');
                    }
                    await repo.grantRole(id, _role);
                  }, success: 'Access granted.');
                  if (ok && context.mounted) Navigator.pop(context, true);
                },
          child: const Text('Add'),
        ),
      ],
    );
  }
}

class _OverridesDialog extends ConsumerStatefulWidget {
  const _OverridesDialog({required this.member});
  final StaffMember member;

  @override
  ConsumerState<_OverridesDialog> createState() => _OverridesDialogState();
}

class _OverridesDialogState extends ConsumerState<_OverridesDialog> {
  late final Map<String, bool> _overrides = {...widget.member.overrides};

  @override
  Widget build(BuildContext context) {
    final perms = ref.watch(_permissionsProvider);
    final iAmPlatformAdmin = ref.watch(platformAccessProvider).value?.isPlatformAdmin ?? false;
    final isSuper = widget.member.role == PlatformRole.superAdmin;
    return AlertDialog(
      title: Text('Access for ${widget.member.fullName ?? widget.member.email ?? ''}'),
      content: SizedBox(
        width: 520,
        height: 480,
        child: AsyncView(
          value: perms,
          builder: (list) => ListView(children: [
            Text(isSuper
                ? 'A super admin has every permission except those marked "Platform admin only". '
                    'Allow one here to give this super admin that right. Each change is audited.'
                : 'Role defaults apply unless overridden. Each change is audited.'),
            for (final p in list)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    Text(permissionLabel(p['code'] as String), style: Theme.of(context).textTheme.titleSmall),
                    if (p['platform_admin_only'] == true) const StatusChip('Platform admin only', tone: StatusTone.warning),
                  ]),
                  if ((p['description'] as String?)?.isNotEmpty == true) Text(p['description'] as String, style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(height: 6),
                  SegmentedButton<int>(
                    segments: const [
                      ButtonSegment(value: 0, label: Text('Role default')),
                      ButtonSegment(value: 1, label: Text('Allow')),
                      ButtonSegment(value: -1, label: Text('Deny')),
                    ],
                    selected: {switch (_overrides[p['code']]) { true => 1, false => -1, null => 0 }},
                    // The database refuses these for anyone but a platform admin.
                    onSelectionChanged: p['platform_admin_only'] == true && !iAmPlatformAdmin ? null : (s) async {
                      final v = s.first;
                      final code = p['code'] as String;
                      final granted = v == 0 ? null : v == 1;
                      if (await runAction(context, () => ref.read(adminRepositoryProvider).setPermissionOverride(widget.member.userId, code, granted))) {
                        setState(() => granted == null ? _overrides.remove(code) : _overrides[code] = granted);
                      }
                    },
                  ),
                ]),
              ),
          ]),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Done'))],
    );
  }
}
