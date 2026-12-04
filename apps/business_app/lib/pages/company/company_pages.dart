import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:shared_validation/shared_validation.dart';

import '../../state.dart';
import 'company_state.dart';

String _d(DateTime d) => Fmt.dateOnly(d);

// =============================================================================
// Sign-up / edit
// =============================================================================

/// Company details: first sign-up (company == null) or edit.
class CompanySetupPage extends ConsumerStatefulWidget {
  const CompanySetupPage({super.key, this.company});
  final Company? company;

  @override
  ConsumerState<CompanySetupPage> createState() => _CompanySetupPageState();
}

class _CompanySetupPageState extends ConsumerState<CompanySetupPage> {
  final _form = GlobalKey<FormState>();
  final _c = {for (final k in ['brand', 'legal', 'owner', 'phone', 'email', 'gstin', 'web', 'city', 'state']) k: TextEditingController()};
  bool _busy = false;

  bool get _editing => widget.company != null;
  bool get _locked => widget.company != null && widget.company!.status != CompanyStatus.pendingVerification;

  @override
  void initState() {
    super.initState();
    final c = widget.company;
    if (c != null) {
      _c['brand']!.text = c.brandName;
      _c['legal']!.text = c.legalName;
      _c['owner']!.text = c.ownerFullName;
      _c['phone']!.text = c.contactPhone;
      _c['email']!.text = c.contactEmail;
      _c['gstin']!.text = c.gstin ?? '';
      _c['web']!.text = c.website ?? '';
      _c['city']!.text = c.city ?? '';
      _c['state']!.text = c.state ?? '';
    } else {
      final user = ref.read(authRepositoryProvider).currentUser;
      _c['email']!.text = user?.email ?? '';
      _c['owner']!.text = (user?.userMetadata?['full_name'] as String?) ?? '';
      _c['phone']!.text = (user?.userMetadata?['phone'] as String?) ?? '';
    }
  }

  @override
  void dispose() {
    for (final c in _c.values) {
      c.dispose();
    }
    super.dispose();
  }

  String _v(String k) => _c[k]!.text.trim();

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    setState(() => _busy = true);
    final repo = ref.read(companyRepositoryProvider);
    final ok = await runAction(context, () async {
      if (_editing) {
        await repo.update(widget.company!.id,
            brandName: _v('brand'),
            legalName: _v('legal'),
            ownerFullName: _v('owner'),
            contactPhone: Validators.normalizePhone(_v('phone'))!,
            contactEmail: _v('email'),
            gstin: _v('gstin').toUpperCase(),
            website: _v('web'),
            city: _v('city'),
            state: _v('state'));
      } else {
        await repo.create(
            brandName: _v('brand'),
            legalName: _v('legal'),
            ownerFullName: _v('owner'),
            contactPhone: Validators.normalizePhone(_v('phone'))!,
            contactEmail: _v('email'),
            gstin: _v('gstin').toUpperCase(),
            website: _v('web'),
            city: _v('city'),
            state: _v('state'));
      }
    }, success: _editing ? 'Company details saved' : 'Company registered. ChargeKaro will review it.');
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      ref.invalidate(myCompanyProvider);
      if (_editing) {
        context.pop();
      } else {
        context.go('/company');
      }
    }
  }

  Widget _field(String key, String label,
          {String? Function(String?)? validator, TextInputType? keyboard, TextCapitalization caps = TextCapitalization.none, String? helper, bool locked = false}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextFormField(
          key: ValueKey('company-$key'),
          controller: _c[key],
          enabled: !locked,
          decoration: InputDecoration(labelText: label, helperText: helper),
          validator: validator,
          keyboardType: keyboard,
          textCapitalization: caps,
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: _editing ? null : IconButton(tooltip: 'Back', icon: const Icon(Icons.arrow_back), onPressed: () => context.go('/setup')),
        title: Text(_editing ? 'Company details' : 'Franchise company'),
      ),
      body: SafeArea(
        child: Form(
          key: _form,
          child: ListView(padding: const EdgeInsets.all(16), children: [
            if (!_editing) ...[
              const Text('For brands that give franchises to station owners (for example GoEV). '
                  'After ChargeKaro approves your company, you add your franchises and see their bookings, revenue and units in one place. '
                  'Franchise owners keep running their own stations.'),
              const SizedBox(height: 16),
            ],
            if (_locked) ...[
              const Text('Brand name, legal name and GSTIN are fixed after approval. Contact ChargeKaro support to change them.'),
              const SizedBox(height: 12),
            ],
            _field('brand', 'Brand name', helper: 'Shown to your franchises, e.g. GoEV',
                validator: Validators.length(min: 2, max: 80, field: 'Brand name'), caps: TextCapitalization.words, locked: _locked),
            _field('legal', 'Legal company name', validator: Validators.length(min: 2, max: 160, field: 'Legal name'), caps: TextCapitalization.words, locked: _locked),
            _field('gstin', 'GSTIN (optional)', validator: Validators.optional(Validators.gstin), caps: TextCapitalization.characters, locked: _locked),
            _field('owner', 'Your full name', validator: Validators.length(min: 2, max: 120, field: 'Name'), caps: TextCapitalization.words),
            _field('phone', 'Contact phone', validator: Validators.phone, keyboard: TextInputType.phone),
            _field('email', 'Contact email', validator: Validators.email, keyboard: TextInputType.emailAddress),
            _field('web', 'Website (optional)', keyboard: TextInputType.url),
            _field('city', 'Head office city (optional)', caps: TextCapitalization.words),
            _field('state', 'Head office state (optional)', caps: TextCapitalization.words),
            const SizedBox(height: 8),
            FilledButton(
              key: const ValueKey('company-submit'),
              onPressed: _busy ? null : _submit,
              child: Text(_editing ? 'Save' : 'Register company'),
            ),
          ]),
        ),
      ),
    );
  }
}

// =============================================================================
// Company home: Dashboard / Franchises / Account
// =============================================================================

class CompanyHomePage extends ConsumerStatefulWidget {
  const CompanyHomePage({super.key});

  @override
  ConsumerState<CompanyHomePage> createState() => _CompanyHomePageState();
}

class _CompanyHomePageState extends ConsumerState<CompanyHomePage> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(myCompanyProvider);
    return AsyncView(
      value: async,
      onRetry: () => ref.invalidate(myCompanyProvider),
      loading: const Scaffold(body: Center(child: CircularProgressIndicator())),
      builder: (company) {
        if (company == null) {
          return Scaffold(
            appBar: AppBar(title: const Text('Company')),
            body: EmptyState(
              icon: Icons.business_rounded,
              title: 'No company yet',
              action: FilledButton(onPressed: () => context.go('/company/setup'), child: const Text('Register a company')),
            ),
          );
        }
        final pages = [
          _DashboardTab(company: company),
          _FranchisesTab(company: company),
          _AccountTab(company: company),
        ];
        return Scaffold(
          body: FadeIndexedStack(index: _tab, children: pages),
          bottomNavigationBar: NavigationBar(
            selectedIndex: _tab,
            onDestinationSelected: (i) => setState(() => _tab = i),
            destinations: [
              const NavigationDestination(icon: Icon(Icons.insights_outlined), selectedIcon: Icon(Icons.insights_rounded), label: 'Dashboard'),
              NavigationDestination(
                icon: Badge(
                  isLabelVisible: company.pendingRequests > 0,
                  label: Text('${company.pendingRequests}'),
                  child: const Icon(Icons.storefront_outlined),
                ),
                selectedIcon: const Icon(Icons.storefront_rounded),
                label: 'Franchises',
              ),
              const NavigationDestination(icon: Icon(Icons.person_outline_rounded), selectedIcon: Icon(Icons.person_rounded), label: 'Account'),
            ],
          ),
        );
      },
    );
  }
}

/// Approval status banner for a company that is not active.
class _StatusBanner extends StatelessWidget {
  const _StatusBanner({required this.company});
  final Company company;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final (icon, title, body) = switch (company.status) {
      CompanyStatus.pendingVerification => (
          Icons.hourglass_top_rounded,
          'Waiting for ChargeKaro approval',
          'We are checking your company details. You can add franchises once it is approved. This usually takes 1 to 2 working days.'
        ),
      CompanyStatus.suspended => (Icons.pause_circle_rounded, 'Company suspended', company.statusReason ?? 'Contact ChargeKaro support.'),
      CompanyStatus.deactivated => (Icons.block_rounded, 'Company deactivated', company.statusReason ?? 'Contact ChargeKaro support.'),
      CompanyStatus.active => (Icons.check_circle_rounded, '', ''),
    };
    return Card(
      color: t.colorScheme.tertiaryContainer,
      child: ListTile(
        leading: Icon(icon, color: t.colorScheme.onTertiaryContainer),
        title: Text(title, style: TextStyle(color: t.colorScheme.onTertiaryContainer, fontWeight: FontWeight.w600)),
        subtitle: Text(body, style: TextStyle(color: t.colorScheme.onTertiaryContainer)),
      ),
    );
  }
}

/// Date presets plus a custom range picker.
class CompanyRangeBar extends ConsumerWidget {
  const CompanyRangeBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final period = ref.watch(companyPeriodProvider);
    final notifier = ref.read(companyPeriodProvider.notifier);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          for (final r in CompanyRange.values)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                key: ValueKey('range-${r.name}'),
                label: Text(r.label),
                selected: period.preset == r,
                onSelected: (_) async {
                  if (r != CompanyRange.custom) return notifier.preset(r);
                  final today = istToday();
                  final picked = await showDateRangePicker(
                    context: context,
                    firstDate: DateTime(today.year - 2),
                    lastDate: today,
                    initialDateRange: DateTimeRange(start: period.from, end: period.to),
                  );
                  if (picked == null) return;
                  final end = picked.end.difference(picked.start).inDays > 366 ? picked.start.add(const Duration(days: 366)) : picked.end;
                  notifier.custom(picked.start, end);
                },
              ),
            ),
        ]),
      ),
      const SizedBox(height: 4),
      Text(period.from == period.to ? _d(period.from) : '${_d(period.from)} to ${_d(period.to)}',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
    ]);
  }
}

/// Headline numbers in a 2-column grid.
class CompanyTotals extends StatelessWidget {
  const CompanyTotals({super.key, required this.report, this.showFranchises = true});
  final CompanyReport report;
  final bool showFranchises;

  @override
  Widget build(BuildContext context) {
    final t = report.totals;
    final tiles = [
      MetricTile(label: 'Revenue', value: t.revenue.format(), icon: Icons.currency_rupee_rounded, accent: Brand.green, caption: 'Prepaid charging'),
      MetricTile(label: 'Units charged', value: formatKwh(t.kwh), icon: Icons.bolt_rounded, accent: Brand.amber),
      MetricTile(label: 'Bookings', value: '${t.bookings}', icon: Icons.event_available_rounded, accent: Brand.ocean, caption: '${t.completed} completed'),
      MetricTile(label: 'Customers', value: '${report.customers}', icon: Icons.people_alt_rounded, accent: const Color(0xFF7C3AED)),
      MetricTile(label: 'Cancelled', value: '${t.cancelled}', icon: Icons.event_busy_rounded),
      MetricTile(
          label: 'No-shows', value: '${t.noShow}', icon: Icons.person_off_rounded, caption: t.bookings == 0 ? null : '${Fmt.percent(t.noShowRate)} of bookings'),
      if (showFranchises) MetricTile(label: 'Franchises', value: '${report.franchises}', icon: Icons.storefront_rounded),
      MetricTile(label: 'Active stations', value: '${report.activeStations}', icon: Icons.ev_station_rounded),
    ];
    return LayoutBuilder(builder: (context, box) {
      final cols = box.maxWidth >= 720 ? 4 : 2;
      final w = (box.maxWidth - (cols - 1) * 8) / cols;
      return Wrap(spacing: 8, runSpacing: 8, children: [for (final tile in tiles) SizedBox(width: w, child: tile)]);
    });
  }
}

/// Bookings per day as a single-series bar chart. Each bar has a tooltip
/// with that day's bookings, revenue and units.
class CompanyDailyChart extends StatelessWidget {
  const CompanyDailyChart({super.key, required this.report, required this.from, required this.to});
  final CompanyReport report;
  final DateTime from;
  final DateTime to;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final byDay = {for (final d in report.daily) DateTime(d.date.year, d.date.month, d.date.day): d};
    final days = <DateTime>[];
    for (var d = from; !d.isAfter(to); d = DateTime(d.year, d.month, d.day + 1)) {
      days.add(d);
    }
    // Long ranges: one bar per week keeps bars readable.
    final weekly = days.length > 45;
    final buckets = <({DateTime start, int bookings, Money revenue, double kwh})>[];
    for (var i = 0; i < days.length; i += weekly ? 7 : 1) {
      final chunk = days.sublist(i, (i + (weekly ? 7 : 1)).clamp(0, days.length));
      var b = 0;
      var r = const Money.zero();
      var k = 0.0;
      for (final d in chunk) {
        final x = byDay[d];
        if (x == null) continue;
        b += x.bookings;
        r = r + x.revenue;
        k += x.kwh;
      }
      buckets.add((start: chunk.first, bookings: b, revenue: r, kwh: k));
    }
    final max = buckets.fold<int>(0, (m, b) => b.bookings > m ? b.bookings : m);
    return SectionCard(
      title: weekly ? 'Bookings per week' : 'Bookings per day',
      child: SizedBox(
        height: 140,
        child: max == 0
            ? Center(child: Text('No bookings in this period', style: t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant)))
            : Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                for (final b in buckets)
                  Expanded(
                    child: Tooltip(
                      message: '${weekly ? 'Week of ' : ''}${_d(b.start)}\n${b.bookings} bookings · ${b.revenue.format()} · ${formatKwh(b.kwh)}',
                      triggerMode: TooltipTriggerMode.tap,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 1),
                        child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                          Container(
                            height: b.bookings == 0 ? 2 : 6 + 124 * b.bookings / max,
                            decoration: BoxDecoration(
                              color: b.bookings == 0 ? t.colorScheme.outlineVariant : t.colorScheme.primary,
                              borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
                            ),
                          ),
                        ]),
                      ),
                    ),
                  ),
              ]),
      ),
    );
  }
}

class _DashboardTab extends ConsumerWidget {
  const _DashboardTab({required this.company});
  final Company company;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final period = ref.watch(companyPeriodProvider);
    final key = (companyId: company.id, from: period.from, to: period.to, businessId: null);
    final report = ref.watch(companyReportProvider(key));
    return Scaffold(
      appBar: AppBar(title: Text(company.brandName), actions: [
        IconButton(tooltip: 'Notifications', icon: const Icon(Icons.notifications_rounded), onPressed: () => context.push('/company/notifications')),
        IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh_rounded), onPressed: () => ref.invalidate(companyReportProvider(key))),
      ]),
      body: RefreshIndicator(
        onRefresh: () async => ref.invalidate(companyReportProvider(key)),
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
          if (!company.isActive) ...[_StatusBanner(company: company), const SizedBox(height: 12)],
          const CompanyRangeBar(),
          const SizedBox(height: 12),
          AsyncView(
            value: report,
            onRetry: () => ref.invalidate(companyReportProvider(key)),
            builder: (r) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              CompanyTotals(report: r),
              const SizedBox(height: 12),
              CompanyDailyChart(report: r, from: period.from, to: period.to),
              const SizedBox(height: 12),
              SectionCard(
                title: 'Franchises',
                child: r.byFranchise.isEmpty
                    ? const Text('No franchises yet. Add them from the Franchises tab.')
                    : Column(children: [
                        for (final f in r.byFranchise)
                          ListTile(
                            key: ValueKey('dash-franchise-${f.businessId}'),
                            contentPadding: EdgeInsets.zero,
                            leading: const CircleAvatar(child: Icon(Icons.storefront_rounded)),
                            title: Text(f.name),
                            subtitle: Text([
                              if (f.city != null) f.city!,
                              '${f.figures.bookings} bookings',
                              formatKwh(f.figures.kwh),
                            ].join(' · ')),
                            trailing: Text(f.figures.revenue.format(), style: const TextStyle(fontWeight: FontWeight.w700)),
                            onTap: () => context.push('/company/franchise/${f.businessId}'),
                          ),
                      ]),
              ),
              for (final n in r.notes)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(n, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
                ),
            ]),
          ),
        ]),
      ),
    );
  }
}

// =============================================================================
// One franchise: its numbers per station
// =============================================================================

class CompanyFranchisePage extends ConsumerWidget {
  const CompanyFranchisePage({super.key, required this.businessId});
  final String businessId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final company = ref.watch(myCompanyProvider).value;
    if (company == null) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    final period = ref.watch(companyPeriodProvider);
    final key = (companyId: company.id, from: period.from, to: period.to, businessId: businessId);
    final report = ref.watch(companyReportProvider(key));
    final franchise = (ref.watch(companyFranchisesProvider(company.id)).value ?? const <Franchise>[])
        .where((f) => f.businessId == businessId)
        .firstOrNull;
    return Scaffold(
      appBar: AppBar(title: Text(franchise?.name ?? 'Franchise')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        if (franchise != null)
          Card(
            child: ListTile(
              leading: const Icon(Icons.person_rounded),
              title: Text(franchise.ownerName),
              subtitle: Text([franchise.contactPhone, franchise.contactEmail, if (franchise.linkedAt != null) 'Joined ${Fmt.date(franchise.linkedAt!)}'].join('\n')),
              isThreeLine: true,
            ),
          ),
        const SizedBox(height: 8),
        const CompanyRangeBar(),
        const SizedBox(height: 12),
        AsyncView(
          value: report,
          onRetry: () => ref.invalidate(companyReportProvider(key)),
          builder: (r) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            CompanyTotals(report: r, showFranchises: false),
            const SizedBox(height: 12),
            CompanyDailyChart(report: r, from: period.from, to: period.to),
            const SizedBox(height: 12),
            SectionCard(
              title: 'Stations',
              child: r.byStation.isEmpty
                  ? const Text('No approved stations yet.')
                  : Column(children: [
                      for (final s in r.byStation)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const CircleAvatar(child: Icon(Icons.ev_station_rounded)),
                          title: Text(s.name),
                          subtitle: Text([
                            s.city,
                            '${s.figures.bookings} bookings',
                            '${s.figures.completed} completed',
                            if (s.figures.noShow > 0) '${s.figures.noShow} no-shows',
                            formatKwh(s.figures.kwh),
                          ].join(' · ')),
                          trailing: Text(s.figures.revenue.format(), style: const TextStyle(fontWeight: FontWeight.w700)),
                        ),
                    ]),
            ),
          ]),
        ),
        const SizedBox(height: 16),
        if (franchise != null)
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
            icon: const Icon(Icons.link_off_rounded),
            label: const Text('Remove from my company'),
            onPressed: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (_) => AlertDialog(
                  title: Text('Remove ${franchise.name}?'),
                  content: const Text('You will stop seeing their bookings and revenue. Their stations keep working as before.'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
                    FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Remove')),
                  ],
                ),
              );
              if (ok != true || !context.mounted) return;
              if (await runAction(context, () => ref.read(companyRepositoryProvider).removeFranchise(company.id, businessId),
                  success: '${franchise.name} removed')) {
                ref.invalidate(companyFranchisesProvider(company.id));
                ref.invalidate(companyReportProvider);
                ref.invalidate(myCompanyProvider);
                if (context.mounted) context.pop();
              }
            },
          ),
      ]),
    );
  }
}

// =============================================================================
// Franchises tab: linked franchises and requests
// =============================================================================

class _FranchisesTab extends ConsumerWidget {
  const _FranchisesTab({required this.company});
  final Company company;

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final sent = await showDialog<bool>(context: context, builder: (_) => _AddFranchiseDialog(company: company));
    if (sent == true) {
      ref.invalidate(companyRequestsProvider(company.id));
      ref.invalidate(companyFranchisesProvider(company.id));
      ref.invalidate(myCompanyProvider);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final franchises = ref.watch(companyFranchisesProvider(company.id));
    final requests = ref.watch(companyRequestsProvider(company.id));
    void refresh() {
      ref.invalidate(companyFranchisesProvider(company.id));
      ref.invalidate(companyRequestsProvider(company.id));
      ref.invalidate(myCompanyProvider);
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Franchises')),
      floatingActionButton: company.isActive
          ? FloatingActionButton.extended(
              key: const ValueKey('add-franchise'),
              onPressed: () => _add(context, ref),
              icon: const Icon(Icons.add_business_rounded),
              label: const Text('Add franchise'),
            )
          : null,
      body: RefreshIndicator(
        onRefresh: () async => refresh(),
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 96), children: [
          if (!company.isActive) ...[_StatusBanner(company: company), const SizedBox(height: 12)],
          SectionCard(
            title: 'Your franchises',
            child: AsyncView(
              value: franchises,
              onRetry: refresh,
              builder: (list) => list.isEmpty
                  ? const Text('No franchises yet. Tap "Add franchise" and enter the email the franchise owner uses for ChargeKaro Business.')
                  : Column(children: [
                      for (final f in list)
                        ListTile(
                          key: ValueKey('franchise-${f.businessId}'),
                          contentPadding: EdgeInsets.zero,
                          leading: const CircleAvatar(child: Icon(Icons.storefront_rounded)),
                          title: Text(f.name),
                          subtitle: Text([
                            f.ownerName,
                            if (f.city != null) f.city!,
                            '${f.stations.length} ${f.stations.length == 1 ? 'station' : 'stations'}',
                          ].join(' · ')),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () => context.push('/company/franchise/${f.businessId}'),
                        ),
                    ]),
            ),
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: 'Requests sent',
            child: AsyncView(
              value: requests,
              onRetry: refresh,
              builder: (list) => list.isEmpty
                  ? const Text('No requests yet.')
                  : Column(children: [
                      for (final r in list)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(switch (r.status) {
                            'accepted' => Icons.check_circle_rounded,
                            'declined' => Icons.cancel_rounded,
                            'cancelled' => Icons.remove_circle_outline_rounded,
                            _ => Icons.schedule_send_rounded,
                          }),
                          title: Text(r.businessName ?? r.invitedEmail),
                          subtitle: Text('${switch (r.status) {
                            'accepted' => 'Accepted',
                            'declined' => 'Declined',
                            'cancelled' => 'Cancelled',
                            _ => 'Waiting for the owner to accept',
                          }} · ${Fmt.date(r.decidedAt ?? r.createdAt)}'),
                          trailing: r.isPending
                              ? TextButton(
                                  onPressed: () async {
                                    if (await runAction(context, () => ref.read(companyRepositoryProvider).cancelRequest(r.id), success: 'Request cancelled')) {
                                      refresh();
                                    }
                                  },
                                  child: const Text('Cancel'),
                                )
                              : null,
                        ),
                    ]),
            ),
          ),
        ]),
      ),
    );
  }
}

class _AddFranchiseDialog extends ConsumerStatefulWidget {
  const _AddFranchiseDialog({required this.company});
  final Company company;

  @override
  ConsumerState<_AddFranchiseDialog> createState() => _AddFranchiseDialogState();
}

class _AddFranchiseDialogState extends ConsumerState<_AddFranchiseDialog> {
  final _form = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _message = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _email.dispose();
    _message.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (!_form.currentState!.validate()) return;
    setState(() => _busy = true);
    final ok = await runAction(
      context,
      () => ref.read(companyRepositoryProvider).requestLink(widget.company.id, _email.text, message: _message.text),
      success: 'Request sent. If ${_email.text.trim()} has a ChargeKaro Business account, they will see it under More > Brand / company.',
    );
    if (!mounted) return;
    if (ok) {
      Navigator.pop(context, true);
    } else {
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Add a franchise'),
        content: Form(
          key: _form,
          child: SizedBox(
            width: 420,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('Enter the email the franchise owner signs in with on ChargeKaro Business. '
                  'They accept the request in their app, then their stations show in your dashboard.'),
              const SizedBox(height: 12),
              TextFormField(
                key: const ValueKey('franchise-email'),
                controller: _email,
                autofocus: true,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'Franchise owner email'),
                validator: Validators.email,
              ),
              const SizedBox(height: 8),
              TextFormField(
                controller: _message,
                maxLength: 500,
                maxLines: 2,
                decoration: const InputDecoration(labelText: 'Message (optional)'),
              ),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('franchise-send'), onPressed: _busy ? null : _send, child: const Text('Send request')),
        ],
      );
}

// =============================================================================
// Account tab
// =============================================================================

class _AccountTab extends ConsumerWidget {
  const _AccountTab({required this.company});
  final Company company;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stations = ref.watch(businessAccessProvider).value ?? const [];
    return Scaffold(
      appBar: AppBar(title: const Text('Account')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        HeroHeader(eyebrow: 'Company owner', title: company.brandName, subtitle: company.status.label),
        const SizedBox(height: 12),
        SectionCard(
          title: 'Company details',
          trailing: TextButton.icon(
            onPressed: () => context.push('/company/edit'),
            icon: const Icon(Icons.edit_rounded, size: 18),
            label: const Text('Edit'),
          ),
          child: Column(children: [
            KeyValue('Legal name', company.legalName),
            KeyValue('GSTIN', company.gstin),
            KeyValue('Owner', company.ownerFullName),
            KeyValue('Phone', company.contactPhone),
            KeyValue('Email', company.contactEmail),
            KeyValue('Website', company.website),
            KeyValue('Head office', [company.city, company.state].whereType<String>().join(', ')),
          ]),
        ),
        const SizedBox(height: 12),
        Card(
          child: Column(children: [
            ListTile(
              leading: const Icon(Icons.notifications_rounded),
              title: const Text('Notifications'),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => context.push('/company/notifications'),
            ),
            if (stations.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.ev_station_rounded),
                title: const Text('Open my stations'),
                subtitle: const Text('Your own station business'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => context.go('/home'),
              ),
            ListTile(
              leading: Icon(Icons.logout_rounded, color: Theme.of(context).colorScheme.error),
              title: const Text('Sign out'),
              onTap: () => signOut(ref.read(authRepositoryProvider), ref.read(notificationRepositoryProvider)),
            ),
          ]),
        ),
      ]),
    );
  }
}

// =============================================================================
// Franchise owner: More > Brand / company
// =============================================================================

class BrandLinkPage extends ConsumerWidget {
  const BrandLinkPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(myCompanyLinksProvider);
    void refresh() {
      ref.invalidate(myCompanyLinksProvider);
      ref.invalidate(businessAccessProvider);
    }

    Future<void> answer(IncomingCompanyRequest r, bool accept) async {
      if (accept) {
        final ok = await showDialog<bool>(
          context: context,
          builder: (_) => AlertDialog(
            title: Text('Join ${r.brandName}?'),
            content: Text('${r.brandName} will see the bookings, revenue and units of ${r.businessName}. '
                'They cannot change your stations, prices, team or bookings. You stay in control.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Accept')),
            ],
          ),
        );
        if (ok != true || !context.mounted) return;
      }
      if (await runAction(context, () => ref.read(companyRepositoryProvider).respond(r.id, accept: accept),
          success: accept ? 'You are now a ${r.brandName} franchise' : 'Request declined')) {
        refresh();
      }
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Brand / company')),
      body: RefreshIndicator(
        onRefresh: () async => refresh(),
        child: AsyncView(
          value: async,
          onRetry: refresh,
          builder: (links) => ListView(padding: const EdgeInsets.all(16), children: [
            const Text('If your station is a franchise of a brand (for example GoEV), the brand can see your bookings, revenue and units. '
                'They cannot change anything.'),
            const SizedBox(height: 12),
            for (final r in links.requests)
              Card(
                key: ValueKey('brand-request-${r.id}'),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${r.brandName} wants to add ${r.businessName} as a franchise', style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 6),
                    Text([r.legalName, r.contactPhone, r.contactEmail].where((s) => s.isNotEmpty).join(' · ')),
                    if (r.message != null) ...[const SizedBox(height: 6), Text('"${r.message}"')],
                    const SizedBox(height: 12),
                    Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                      TextButton(onPressed: () => answer(r, false), child: const Text('Decline')),
                      const SizedBox(width: 8),
                      FilledButton(key: ValueKey('brand-accept-${r.id}'), onPressed: () => answer(r, true), child: const Text('Accept')),
                    ]),
                  ]),
                ),
              ),
            if (links.links.isNotEmpty)
              SectionCard(
                title: 'Your brand',
                child: Column(children: [
                  for (final l in links.links)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const CircleAvatar(child: Icon(Icons.verified_rounded)),
                      title: Text('${l.businessName} is a ${l.brandName} franchise'),
                      subtitle: Text([l.contactPhone, l.contactEmail, if (l.date != null) 'Since ${Fmt.date(l.date!)}'].join(' · ')),
                    ),
                  const SizedBox(height: 8),
                  const Text('To leave the brand, ask the brand or ChargeKaro support to remove the link.'),
                ]),
              ),
            if (links.requests.isEmpty && links.links.isEmpty)
              const EmptyState(icon: Icons.storefront_outlined, title: 'Not part of a brand', message: 'Requests from franchise brands show here.'),
          ]),
        ),
      ),
    );
  }
}
