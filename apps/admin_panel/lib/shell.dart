import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import 'pages/attention_page.dart';
import 'pages/support_page.dart';

class _Destination {
  const _Destination(this.path, this.label, this.icon, this.permissions);
  final String path;
  final String label;
  final IconData icon;

  /// Shown when the caller has any of these. Empty means any active
  /// platform staff member.
  final List<String> permissions;

  bool visibleTo(PlatformAccess a) => permissions.isEmpty || permissions.any(a.can);
}

/// The menu. Pages that used to have their own item live inside these now
/// (see [menuPathFor]); their old links still work.
const _destinations = [
  _Destination('/', 'Dashboard', Icons.space_dashboard_rounded, []),
  _Destination('/attention', 'Attention', Icons.priority_high_rounded, attentionPermissions),
  _Destination('/companies', 'Companies', Icons.business_rounded, [PlatformPermission.businessesRead]),
  _Destination('/stations', 'Stations', Icons.ev_station_rounded, [PlatformPermission.businessesRead]),
  _Destination('/garages', 'Garages', Icons.car_repair_rounded, [PlatformPermission.garagesManage, PlatformPermission.assistanceReadAll]),
  _Destination('/restaurants', 'Restaurants', Icons.restaurant_rounded, [PlatformPermission.restaurantsManage]),
  _Destination('/users', 'Users', Icons.people_alt_rounded, [PlatformPermission.usersRead]),
  _Destination('/support', 'Support', Icons.support_agent_rounded, [PlatformPermission.supportRead]),
  _Destination('/finance', 'Finance', Icons.account_balance_rounded, [PlatformPermission.financeRead]),
  _Destination('/staff', 'Admins', Icons.admin_panel_settings_rounded, [PlatformPermission.adminsManage]),
  _Destination('/settings', 'Settings', Icons.tune_rounded,
      [PlatformPermission.settingsManage, PlatformPermission.vehiclesManage, PlatformPermission.connectorsManage, PlatformPermission.documentTypesManage]),
  _Destination('/security', 'Security', Icons.gpp_maybe_rounded, [PlatformPermission.securityRead, PlatformPermission.auditRead]),
];

/// Permissions that give at least one Attention tab.
const attentionPermissions = [
  PlatformPermission.connectorsManage,
  PlatformPermission.locationsManage,
  PlatformPermission.applicationsReview,
  PlatformPermission.garagesManage,
  PlatformPermission.restaurantsManage,
  PlatformPermission.stationsManage,
];

/// Which menu item a page belongs to, for pages without their own item.
String menuPathFor(String location) {
  final path = Uri.parse(location).path;
  const homes = {
    '/applications': '/attention',
    '/connectors': '/attention',
    '/locations': '/attention',
    '/partners': '/attention',
    '/reports': '/attention',
    '/bookings': '/stations',
    '/assistance': '/garages',
    '/payouts': '/finance',
    '/cars': '/settings',
    '/audit': '/security',
  };
  for (final e in homes.entries) {
    if (path == e.key || path.startsWith('${e.key}/')) return e.value;
  }
  return path;
}

/// Marks a page shown inside another page's tab: [PageFrame] then drops its
/// own big title and side padding, keeping its filters and buttons.
class EmbeddedPage extends InheritedWidget {
  const EmbeddedPage({super.key, required super.child});

  static bool of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<EmbeddedPage>() != null;

  @override
  bool updateShouldNotify(EmbeddedPage oldWidget) => false;
}

/// Sidebar layout. Navigation is filtered by the caller's permissions from
/// the database; pages and RPCs re-check on their own.
class AdminShell extends ConsumerWidget {
  const AdminShell({super.key, required this.location, required this.child});

  final String location;
  final Widget child;

  /// Where the system back button goes. Sections are opened with go() (from
  /// the menu or dashboard tiles), so there is no history to pop: a detail
  /// page goes back to its list, a section to the dashboard, and only the
  /// dashboard lets back leave the app.
  static String backTarget(String location) {
    final segments = Uri.parse(location).pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.length > 1) return '/${segments.first}';
    return '/';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final atHome = Uri.parse(location).path == '/';
    return PopScope(
      canPop: atHome,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) context.go(backTarget(location));
      },
      child: _content(context, ref),
    );
  }

  Widget _content(BuildContext context, WidgetRef ref) {
    final access = ref.watch(platformAccessProvider);
    return access.when(
      loading: () => const Scaffold(body: Center(child: CircularProgressIndicator())),
      error: (e, _) => Scaffold(
        body: ErrorState(failure: AppFailure.from(e), onRetry: () => ref.invalidate(platformAccessProvider)),
      ),
      data: (a) {
        if (!a.isStaff) return const _NoAccess();
        // Android back: a detail page goes to its list, any other page goes to
        // the dashboard, and only the dashboard closes the app. Pages are
        // opened with go(), so without this back would leave the app.
        Widget withBack(Widget child) => PopScope(
              canPop: location == '/',
              onPopInvokedWithResult: (didPop, _) {
                if (didPop) return;
                final router = GoRouter.of(context);
                if (router.canPop()) {
                  router.pop();
                  return;
                }
                router.go(parentLocation(location));
              },
              child: child,
            );
        // Support-only staff have no dashboard: '/' shows the Support page.
        final supportHome = supportIsHome(a);
        final items = _destinations.where((d) => d.visibleTo(a)).where((d) => !(supportHome && d.path == '/')).toList();
        final here = menuPathFor(supportHome && location == '/' ? '/support' : location);
        final current = items.lastIndexWhere((d) => d.path == '/' ? here == '/' : here.startsWith(d.path));
        final width = MediaQuery.sizeOf(context).width;
        final wide = width >= 1000;
        final unread = ref.watch(unreadNotificationsProvider).value ?? 0;

        final attention = ref.watch(attentionCountsProvider).value?.total ?? 0;
        final supportWaiting = a.can(PlatformPermission.supportRead) ? ref.watch(supportOverviewProvider).value?.waiting ?? 0 : 0;
        // Loads the list's names, so newly approved connectors show properly.
        ref.watch(connectorTypesProvider);

        Widget icon(_Destination d) => d.path == '/attention' && attention > 0
            ? Badge(label: Text('$attention'), child: Icon(d.icon))
            : d.path == '/support' && supportWaiting > 0
                ? Badge(label: Text('$supportWaiting'), child: Icon(d.icon))
                : Icon(d.icon);

        final bell = IconButton(
          key: const Key('notifications-bell'),
          tooltip: 'Notifications',
          icon: unread > 0 ? Badge(label: Text('$unread'), child: const Icon(Icons.notifications_rounded)) : const Icon(Icons.notifications_none_rounded),
          onPressed: () => context.go('/notifications'),
        );

        // Phones: a rail would leave too little room for content, so use a drawer.
        if (width < 600) {
          return withBack(Scaffold(
            appBar: AppBar(
              title: Text(current < 0 ? (location.startsWith('/notifications') ? 'Notifications' : 'ChargeKaro Admin') : items[current].label),
              actions: [
                bell,
                IconButton(
                  tooltip: 'Change password',
                  icon: const Icon(Icons.password_rounded),
                  onPressed: () => context.go('/set-password'),
                ),
                IconButton(
                  tooltip: 'Sign out',
                  icon: const Icon(Icons.logout),
                  onPressed: () => ref.read(authRepositoryProvider).signOut(),
                ),
              ],
            ),
            drawer: NavigationDrawer(
              selectedIndex: current < 0 ? null : current,
              onDestinationSelected: (i) {
                Navigator.of(context).pop();
                context.go(items[i].path);
              },
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(28, 16, 16, 8),
                  child: Row(
                    children: [
                      const ChargeLogo(size: 30, animate: false),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('ChargeKaro', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                            Text(a.role?.label ?? '', style: Theme.of(context).textTheme.labelMedium),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                for (final d in items) NavigationDrawerDestination(icon: icon(d), label: Text(d.label)),
              ],
            ),
            body: SafeArea(child: child),
          ));
        }

        final rail = NavigationRail(
          extended: wide,
          selectedIndex: current < 0 ? null : current,
          onDestinationSelected: (i) => context.go(items[i].path),
          leading: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: wide
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const ChargeLogo(size: 30, animate: false),
                      const SizedBox(width: 8),
                      Text('ChargeKaro', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                    ],
                  )
                : const ChargeLogo(size: 30, animate: false),
          ),
          trailing: Expanded(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (wide) Text(a.role?.label ?? '', style: Theme.of(context).textTheme.labelMedium),
                    bell,
                    IconButton(
                      tooltip: 'Change password',
                      icon: const Icon(Icons.password_rounded),
                      onPressed: () => context.go('/set-password'),
                    ),
                    IconButton(
                      tooltip: 'Sign out',
                      icon: const Icon(Icons.logout),
                      onPressed: () => ref.read(authRepositoryProvider).signOut(),
                    ),
                  ],
                ),
              ),
            ),
          ),
          destinations: [for (final d in items) NavigationRailDestination(icon: icon(d), label: Text(d.label))],
        );
        return withBack(Scaffold(
          body: SafeArea(
            child: Row(
              children: [
                // Scrolls when the window is too short for every section.
                LayoutBuilder(
                  builder: (context, box) => SingleChildScrollView(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(minHeight: box.maxHeight),
                      child: IntrinsicHeight(child: rail),
                    ),
                  ),
                ),
                Expanded(child: child),
              ],
            ),
          ),
        ));
      },
    );
  }
}

/// Where Android back goes from [location]: '/users/abc' → '/users',
/// '/stations/points' → '/stations', '/stations' → '/'.
String parentLocation(String location) {
  final segments = Uri.parse(location).pathSegments.where((s) => s.isNotEmpty).toList();
  return segments.length > 1 ? '/${segments.first}' : '/';
}

class _NoAccess extends ConsumerWidget {
  const _NoAccess();

  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
    body: EmptyState(
      icon: Icons.lock_outline,
      title: 'No admin access',
      message:
          'This account is not an active platform staff member. Access is granted by a platform admin or super admin; '
          'it cannot be requested from here.',
      action: OutlinedButton(onPressed: () => ref.read(authRepositoryProvider).signOut(), child: const Text('Sign out')),
    ),
  );
}

/// Standard page frame: title, optional actions and a body.
class PageFrame extends StatelessWidget {
  const PageFrame({super.key, required this.title, required this.child, this.actions = const [], this.scroll = true});

  final String title;
  final Widget child;
  final List<Widget> actions;
  final bool scroll;

  @override
  Widget build(BuildContext context) {
    final embedded = EmbeddedPage.of(context);
    final gutter = embedded ? 0.0 : (MediaQuery.sizeOf(context).width < 600 ? 16.0 : 24.0);
    final header = embedded
        ? (actions.isEmpty
            ? const SizedBox(height: 8)
            : Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 12),
                child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: actions),
              ))
        : Padding(
            padding: EdgeInsets.fromLTRB(gutter, gutter, gutter, 16),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              runSpacing: 8,
              spacing: 8,
              children: [
                Text(title, style: Theme.of(context).textTheme.headlineMedium),
                Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: actions),
              ],
            ),
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        Expanded(
          child: scroll
              ? SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(gutter, 0, gutter, embedded ? 16 : gutter),
                  child: Entrance(index: 1, child: child),
                )
              : Padding(
                  padding: EdgeInsets.fromLTRB(gutter, 0, gutter, 0),
                  child: Entrance(index: 1, child: child),
                ),
        ),
      ],
    );
  }
}

/// Wraps content that needs a permission the caller lacks.
class RequiresPermission extends ConsumerWidget {
  const RequiresPermission(this.permission, {super.key, required this.child});

  final String permission;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ok = ref.watch(platformAccessProvider).value?.can(permission) ?? false;
    if (ok) return child;
    return const EmptyState(
      icon: Icons.lock_outline,
      title: 'Not available for your role',
      message: 'Ask a platform admin if you need this permission.',
    );
  }
}

/// Staff who can see support tickets but not the dashboard figures (the
/// Customer support role) land on the Support page.
bool supportIsHome(PlatformAccess a) =>
    a.can(PlatformPermission.supportRead) && !a.can(PlatformPermission.reportsOperational);

bool can(WidgetRef ref, String permission) => ref.watch(platformAccessProvider).value?.can(permission) ?? false;
