import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../shell.dart';

StatusTone _tone(CompanyStatus s) => switch (s) {
      CompanyStatus.pendingVerification => StatusTone.warning,
      CompanyStatus.active => StatusTone.success,
      CompanyStatus.suspended => StatusTone.danger,
      CompanyStatus.deactivated => StatusTone.neutral,
    };

final _companiesProvider = FutureProvider.autoDispose<List<Company>>((ref) => ref.watch(companyRepositoryProvider).adminList());

final _companyDetailProvider = FutureProvider.autoDispose.family<({Company company, List<Franchise> franchises, List<CompanyLinkRequest> requests}), String>(
    (ref, id) => ref.watch(companyRepositoryProvider).adminGet(id));

/// Last 30 days for the admin summary.
final _companyReportProvider = FutureProvider.autoDispose.family<CompanyReport, String>((ref, id) {
  final now = DateTime.now().toUtc().add(const Duration(hours: 5, minutes: 30));
  final to = DateTime(now.year, now.month, now.day);
  return ref.watch(companyRepositoryProvider).report(id, to.subtract(const Duration(days: 29)), to);
});

/// Franchise companies (brands): approve them and link their franchises.
class CompaniesPage extends ConsumerStatefulWidget {
  const CompaniesPage({super.key});

  @override
  ConsumerState<CompaniesPage> createState() => _CompaniesPageState();
}

class _CompaniesPageState extends ConsumerState<CompaniesPage> {
  CompanyStatus? _filter;

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(_companiesProvider);
    return PageFrame(
      title: 'Companies',
      scroll: false,
      actions: [IconButton(tooltip: 'Refresh', onPressed: () => ref.invalidate(_companiesProvider), icon: const Icon(Icons.refresh))],
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('Brands that give franchises to station owners (for example GoEV). '
            'Approve a company, then link its franchises. The company sees bookings, revenue and units of its franchises; it cannot change them.'),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final s in <CompanyStatus?>[null, ...CompanyStatus.values])
            ChoiceChip(
              label: Text((s?.label ?? 'All') + (async.hasValue ? ' (${async.value!.where((c) => s == null || c.status == s).length})' : '')),
              selected: _filter == s,
              onSelected: (_) => setState(() => _filter = s),
            ),
        ]),
        const SizedBox(height: 12),
        Expanded(
          child: AsyncView(
            value: async,
            onRetry: () => ref.invalidate(_companiesProvider),
            builder: (all) {
              final list = all.where((c) => _filter == null || c.status == _filter).toList();
              if (list.isEmpty) return const Center(child: Text('No companies here yet.'));
              return ListView.separated(
                itemCount: list.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (_, i) {
                  final c = list[i];
                  return ListTile(
                    key: ValueKey('company-${c.id}'),
                    leading: const CircleAvatar(child: Icon(Icons.business_rounded)),
                    title: Text(c.brandName),
                    subtitle: Text([
                      c.legalName,
                      '${c.franchiseCount} franchises',
                      '${c.stationCount} active stations',
                      if (c.createdAt != null) 'Registered ${Fmt.date(c.createdAt!)}',
                    ].join(' · ')),
                    trailing: StatusChip(c.status.label, tone: _tone(c.status)),
                    onTap: () => context.go('/companies/${c.id}'),
                  );
                },
              );
            },
          ),
        ),
      ]),
    );
  }
}

class CompanyDetailPage extends ConsumerWidget {
  const CompanyDetailPage({super.key, required this.id});
  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(_companyDetailProvider(id));
    final access = ref.watch(platformAccessProvider).value ?? PlatformAccess.none;
    final canManage = access.can(PlatformPermission.businessesManage);
    void refresh() {
      ref.invalidate(_companyDetailProvider(id));
      ref.invalidate(_companyReportProvider(id));
      ref.invalidate(_companiesProvider);
    }

    return PageFrame(
      title: async.value?.company.brandName ?? 'Company',
      actions: [
        TextButton.icon(onPressed: () => context.go('/companies'), icon: const Icon(Icons.arrow_back), label: const Text('Companies')),
        IconButton(tooltip: 'Refresh', onPressed: refresh, icon: const Icon(Icons.refresh)),
      ],
      child: AsyncView(
        value: async,
        onRetry: refresh,
        builder: (d) {
          final c = d.company;
          Future<void> setStatus(CompanyStatus s) async {
            String? reason;
            if (s != CompanyStatus.active) {
              reason = await _askReason(context, s == CompanyStatus.suspended ? 'Suspend ${c.brandName}' : 'Deactivate ${c.brandName}',
                  s == CompanyStatus.deactivated ? 'All franchises are released from the company.' : 'The company keeps its franchises but cannot add new ones.');
              if (reason == null) return;
            }
            if (!context.mounted) return;
            if (await runAction(context, () => ref.read(companyRepositoryProvider).adminSetStatus(c.id, s, reason: reason),
                success: '${c.brandName}: ${s.label}')) {
              refresh();
            }
          }

          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SectionCard(
              title: 'Company',
              trailing: StatusChip(c.status.label, tone: _tone(c.status)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                KeyValue('Brand name', c.brandName),
                KeyValue('Legal name', c.legalName),
                KeyValue('GSTIN', c.gstin),
                KeyValue('Contact', [c.ownerFullName, c.contactPhone, c.contactEmail].join(' · ')),
                KeyValue('Login', [c.ownerName, c.ownerEmail, c.ownerPhone].whereType<String>().join(' · ')),
                KeyValue('Website', c.website),
                KeyValue('Head office', [c.city, c.state].whereType<String>().join(', ')),
                if (c.createdAt != null) KeyValue('Registered', Fmt.dateTime(c.createdAt!)),
                if (c.statusReason != null) KeyValue('Status reason', c.statusReason),
                if (canManage) ...[
                  const SizedBox(height: 12),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    if (c.status != CompanyStatus.active)
                      FilledButton.icon(
                        key: const ValueKey('company-approve'),
                        onPressed: () => setStatus(CompanyStatus.active),
                        icon: const Icon(Icons.check_rounded),
                        label: Text(c.status == CompanyStatus.pendingVerification ? 'Approve' : 'Reactivate'),
                      ),
                    if (c.status == CompanyStatus.active)
                      OutlinedButton.icon(onPressed: () => setStatus(CompanyStatus.suspended), icon: const Icon(Icons.pause_rounded), label: const Text('Suspend')),
                    if (c.status != CompanyStatus.deactivated)
                      OutlinedButton.icon(onPressed: () => setStatus(CompanyStatus.deactivated), icon: const Icon(Icons.block_rounded), label: const Text('Deactivate')),
                  ]),
                ],
              ]),
            ),
            const SizedBox(height: 16),
            SectionCard(
              title: 'Last 30 days',
              child: AsyncView(
                value: ref.watch(_companyReportProvider(id)),
                onRetry: () => ref.invalidate(_companyReportProvider(id)),
                builder: (r) => Wrap(spacing: 24, runSpacing: 8, children: [
                  _Figure('Bookings', '${r.totals.bookings}'),
                  _Figure('Completed', '${r.totals.completed}'),
                  _Figure('Revenue (prepaid)', r.totals.revenue.format()),
                  _Figure('Units', formatKwh(r.totals.kwh)),
                  _Figure('No-shows', '${r.totals.noShow}'),
                  _Figure('Customers', '${r.customers}'),
                ]),
              ),
            ),
            const SizedBox(height: 16),
            SectionCard(
              title: 'Franchises (${d.franchises.length})',
              trailing: canManage && c.isActive
                  ? FilledButton.tonalIcon(
                      key: const ValueKey('company-link'),
                      onPressed: () async {
                        if (await showDialog<bool>(context: context, builder: (_) => _LinkDialog(company: c)) == true) refresh();
                      },
                      icon: const Icon(Icons.add_link_rounded),
                      label: const Text('Link a franchise'),
                    )
                  : null,
              child: d.franchises.isEmpty
                  ? const Text('No franchises linked yet.')
                  : Column(children: [
                      for (final f in d.franchises)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const CircleAvatar(child: Icon(Icons.storefront_rounded)),
                          title: Text(f.name),
                          subtitle: Text([
                            f.ownerName,
                            f.contactEmail,
                            if (f.stations.isNotEmpty) f.stations.map((s) => s.name).join(', '),
                            if (f.linkedAt != null) 'Linked ${Fmt.date(f.linkedAt!)}',
                          ].join(' · ')),
                          trailing: canManage
                              ? IconButton(
                                  tooltip: 'Remove from company',
                                  icon: const Icon(Icons.link_off_rounded),
                                  onPressed: () async {
                                    final reason = await _askReason(context, 'Remove ${f.name}', 'The franchise keeps working; the company stops seeing it.');
                                    if (reason == null || !context.mounted) return;
                                    if (await runAction(context, () => ref.read(companyRepositoryProvider).removeFranchise(c.id, f.businessId, reason: reason),
                                        success: '${f.name} removed')) {
                                      refresh();
                                    }
                                  },
                                )
                              : null,
                        ),
                    ]),
            ),
            const SizedBox(height: 16),
            SectionCard(
              title: 'Requests sent by the company',
              child: d.requests.isEmpty
                  ? const Text('None.')
                  : Column(children: [
                      for (final r in d.requests)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(r.businessName ?? r.invitedEmail),
                          subtitle: Text('${r.invitedEmail} · ${Fmt.dateTime(r.createdAt)}'),
                          trailing: StatusChip(r.status, tone: r.status == 'accepted' ? StatusTone.success : (r.isPending ? StatusTone.warning : StatusTone.neutral)),
                        ),
                    ]),
            ),
          ]);
        },
      ),
    );
  }
}

class _Figure extends StatelessWidget {
  const _Figure(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Text(label, style: t.textTheme.labelMedium?.copyWith(color: t.colorScheme.onSurfaceVariant)),
      Text(value, style: t.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
    ]);
  }
}

Future<String?> _askReason(BuildContext context, String title, String hint) {
  final c = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(hint),
          const SizedBox(height: 12),
          TextField(controller: c, autofocus: true, maxLength: 500, decoration: const InputDecoration(labelText: 'Reason (the owner sees this)')),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            if (c.text.trim().length >= 3) Navigator.pop(ctx, c.text.trim());
          },
          child: const Text('Confirm'),
        ),
      ],
    ),
  );
}

class _LinkDialog extends ConsumerStatefulWidget {
  const _LinkDialog({required this.company});
  final Company company;

  @override
  ConsumerState<_LinkDialog> createState() => _LinkDialogState();
}

class _LinkDialogState extends ConsumerState<_LinkDialog> {
  final _query = TextEditingController();
  List<Franchise>? _results;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _search();
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    setState(() => _busy = true);
    try {
      final r = await ref.read(companyRepositoryProvider).adminLinkable(_query.text);
      if (mounted) setState(() => _results = r);
    } catch (_) {
      if (mounted) setState(() => _results = const []);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _link(Franchise f) async {
    final reason = await _askReason(context, 'Link ${f.name} to ${widget.company.brandName}',
        'Use this when the franchise agreement is already signed. The franchise owner is notified.');
    if (reason == null || !mounted) return;
    if (await runAction(context, () => ref.read(companyRepositoryProvider).adminLink(widget.company.id, f.businessId, reason: reason),
        success: '${f.name} linked')) {
      if (mounted) Navigator.pop(context, true);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text('Link a franchise to ${widget.company.brandName}'),
        content: SizedBox(
          width: 520,
          height: 420,
          child: Column(children: [
            TextField(
              controller: _query,
              decoration: InputDecoration(
                labelText: 'Search business, owner or email',
                suffixIcon: IconButton(icon: const Icon(Icons.search), onPressed: _search),
              ),
              onSubmitted: (_) => _search(),
            ),
            const SizedBox(height: 8),
            if (_busy) const LinearProgressIndicator(),
            Expanded(
              child: (_results ?? const []).isEmpty
                  ? Center(child: Text(_results == null ? '' : 'No unlinked businesses match.'))
                  : ListView(children: [
                      for (final f in _results!)
                        ListTile(
                          title: Text(f.name),
                          subtitle: Text('${f.ownerName} · ${f.contactEmail} · ${f.businessStatus}'),
                          trailing: TextButton(onPressed: () => _link(f), child: const Text('Link')),
                        ),
                    ]),
            ),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
      );
}
