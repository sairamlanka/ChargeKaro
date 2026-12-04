import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../shell.dart';
import 'applications_page.dart';
import 'connectors_page.dart';
import 'garages_page.dart';
import 'locations_page.dart';
import 'partner_requests_page.dart';
import 'reports_page.dart';
import 'restaurants_page.dart';

/// What is waiting for an admin (admin_attention_counts). A key is missing
/// when the caller may not see that list.
class AttentionCounts {
  const AttentionCounts(this.values);
  factory AttentionCounts.fromJson(Object? json) => AttentionCounts({
        for (final e in Map<String, dynamic>.from((json as Map?) ?? const {}).entries)
          if (e.value is num) e.key: (e.value as num).toInt(),
      });

  final Map<String, int> values;

  int? operator [](String key) => values[key];

  /// The menu badge: everything an admin must decide. Requests still looking
  /// for a garage are shown on the Garages page instead.
  int get total => values.entries.where((e) => e.key != 'roadside_unassigned').fold(0, (s, e) => s + e.value);
}

final attentionCountsProvider = FutureProvider.autoDispose<AttentionCounts>((ref) async {
  final access = ref.watch(platformAccessProvider).value;
  if (access == null || !access.isStaff || !attentionPermissions.any(access.can)) return const AttentionCounts({});
  return AttentionCounts.fromJson(await ref.watch(supabaseClientProvider).rpc('admin_attention_counts'));
});

class _Tab {
  const _Tab(this.key, this.label, this.icon, this.permission, this.builder);
  final String key;
  final String label;
  final IconData icon;
  final String permission;
  final Widget Function(String? filter) builder;
}

final _tabs = <_Tab>[
  _Tab('connectors', 'Connectors', Icons.power_rounded, PlatformPermission.connectorsManage, (_) => const ConnectorsPage()),
  _Tab('locations', 'Locations', Icons.location_city_rounded, PlatformPermission.locationsManage, (_) => const LocationsPage()),
  _Tab('applications', 'Station applications', Icons.assignment_rounded, PlatformPermission.applicationsReview,
      (f) => ApplicationsPage(initialFilter: f)),
  _Tab('garages', 'Garages', Icons.car_repair_rounded, PlatformPermission.garagesManage, (_) => const GaragesPage(verificationQueue: true)),
  _Tab('restaurants', 'Restaurants', Icons.restaurant_rounded, PlatformPermission.restaurantsManage,
      (_) => const RestaurantsPage(verificationQueue: true)),
  _Tab('partners', 'Partner requests', Icons.handshake_rounded, PlatformPermission.applicationsReview, (_) => const PartnerRequestsPage()),
  _Tab('reports', 'Customer reports', Icons.flag_rounded, PlatformPermission.stationsManage, (_) => const ReportsPage()),
];

/// One place for everything waiting on an admin: new connector and location
/// requests, station applications, garages to verify, website partner
/// requests and customer problem reports. Each tab is the full page it
/// replaces, so approving works the same as before.
class AttentionPage extends ConsumerStatefulWidget {
  const AttentionPage({super.key, this.initialTab, this.filter});

  /// A tab key such as 'connectors'. Defaults to the first tab with
  /// something waiting.
  final String? initialTab;

  /// Passed to the tab (e.g. an Applications filter from a dashboard tile).
  final String? filter;

  @override
  ConsumerState<AttentionPage> createState() => _AttentionPageState();
}

class _AttentionPageState extends ConsumerState<AttentionPage> {
  String? _selected;

  @override
  Widget build(BuildContext context) {
    final access = ref.watch(platformAccessProvider).value;
    final tabs = _tabs.where((t) => access?.can(t.permission) ?? false).toList();
    final counts = ref.watch(attentionCountsProvider).value ?? const AttentionCounts({});
    if (tabs.isEmpty) {
      return const EmptyState(icon: Icons.lock_outline, title: 'Not available for your role');
    }
    _selected ??= tabs.any((t) => t.key == widget.initialTab)
        ? widget.initialTab
        : (tabs.where((t) => (counts[t.key] ?? 0) > 0).firstOrNull ?? tabs.first).key;
    final current = tabs.firstWhere((t) => t.key == _selected, orElse: () => tabs.first);

    return PageFrame(
      title: 'Attention',
      scroll: false,
      actions: [
        IconButton(tooltip: 'Refresh counts', onPressed: () => ref.invalidate(attentionCountsProvider), icon: const Icon(Icons.refresh)),
      ],
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Everything waiting for an admin, in one place.', style: Theme.of(context).textTheme.bodyMedium),
        const SizedBox(height: 12),
        _TabGrid(
          tabs: tabs,
          counts: counts,
          selected: current.key,
          onSelect: (k) {
            setState(() => _selected = k);
            ref.invalidate(attentionCountsProvider);
          },
        ),
        const Divider(height: 24),
        Expanded(
          child: EmbeddedPage(
            child: KeyedSubtree(
              key: ValueKey('attention-${current.key}'),
              child: current.builder(current.key == widget.initialTab ? widget.filter : null),
            ),
          ),
        ),
      ]),
    );
  }
}

/// Tabs as tappable tiles with their counts: two per row on a phone, so the
/// long names never squash.
class _TabGrid extends StatelessWidget {
  const _TabGrid({required this.tabs, required this.counts, required this.selected, required this.onSelect});
  final List<_Tab> tabs;
  final AttentionCounts counts;
  final String selected;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return LayoutBuilder(builder: (context, c) {
      final cols = c.maxWidth < 600 ? 2 : (c.maxWidth < 1000 ? 3 : 6);
      final w = (c.maxWidth - (cols - 1) * 8) / cols;
      return Wrap(spacing: 8, runSpacing: 8, children: [
        for (final tab in tabs)
          SizedBox(
            width: w,
            child: Material(
              color: tab.key == selected ? t.colorScheme.primaryContainer : t.colorScheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(12),
              child: InkWell(
                key: ValueKey('attention-tab-${tab.key}'),
                borderRadius: BorderRadius.circular(12),
                onTap: () => onSelect(tab.key),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    child: Row(children: [
                      Icon(tab.icon, size: 18, color: tab.key == selected ? t.colorScheme.onPrimaryContainer : t.colorScheme.onSurfaceVariant),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          tab.label,
                          style: t.textTheme.labelLarge?.copyWith(
                            fontWeight: tab.key == selected ? FontWeight.w700 : FontWeight.w500,
                            color: tab.key == selected ? t.colorScheme.onPrimaryContainer : null,
                          ),
                        ),
                      ),
                      if (counts[tab.key] != null) _Count(counts[tab.key]!),
                    ]),
                  ),
                ),
              ),
            ),
          ),
      ]);
    });
  }
}

class _Count extends StatelessWidget {
  const _Count(this.n);
  final int n;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: n > 0 ? Brand.amber : t.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text('$n',
          style: t.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700, color: n > 0 ? Colors.black87 : t.colorScheme.onSurfaceVariant)),
    );
  }
}

/// Opens Attention on a tab, for old links such as /connectors.
String attentionLink(String tab, {String? filter}) =>
    Uri(path: '/attention', queryParameters: {'tab': tab, 'filter': ?filter}).toString();

/// Small helper so pages can jump to Attention.
void goToAttention(BuildContext context, String tab) => context.go(attentionLink(tab));
