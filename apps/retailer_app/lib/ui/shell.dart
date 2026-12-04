import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_ui/shared_ui.dart';

import '../l10n/l10n.dart';
import '../state/providers.dart';
import 'profile/verify_email_screen.dart';
import 'scan/scan_screen.dart' show scanButtonKey;

/// Explore, Bookings, Scan (middle), Assistance and Map. A rail on wide
/// screens; on phones a white rounded bar where the selected tab sits in a
/// green pill and Scan is a round green button. Scan opens the QR scanner
/// on top of the tabs; Profile is the person icon at the top right of the
/// header.
class HomeShell extends ConsumerWidget {
  const HomeShell({super.key, required this.shell});
  final StatefulNavigationShell shell;

  /// Bar position of the Scan button. Tabs after it are one branch lower.
  static const scanIndex = 2;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final upcoming = ref.watch(nextBookingProvider) != null;
    final selected = shell.currentIndex >= scanIndex ? shell.currentIndex + 1 : shell.currentIndex;
    void go(int i) {
      if (i == scanIndex) {
        context.push('/scan');
        return;
      }
      final branch = i > scanIndex ? i - 1 : i;
      shell.goBranch(branch, initialLocation: branch == shell.currentIndex);
    }

    final destinations = [
      (Icons.explore_outlined, Icons.explore_rounded, l(K.navExplore), false),
      (Icons.event_note_outlined, Icons.event_note_rounded, l(K.navBookings), upcoming),
      (Icons.qr_code_scanner_rounded, Icons.qr_code_scanner_rounded, l(K.navScan), false),
      (Icons.car_repair_outlined, Icons.car_repair_rounded, l(K.navAssistance), false),
      (Icons.map_outlined, Icons.map_rounded, l(K.navMap), false),
    ];
    Widget icon(IconData i, bool badge) => switch (i) {
          Icons.qr_code_scanner_rounded => const _ScanButton(),
          _ => badge ? Badge(smallSize: 8, child: Icon(i)) : Icon(i),
        };
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final body = Stack(children: [shell, const EmailVerifyPrompt()]);
    if (wide) {
      return Scaffold(
        body: Row(children: [
          NavigationRail(
            selectedIndex: selected,
            onDestinationSelected: go,
            labelType: NavigationRailLabelType.all,
            destinations: [
              for (final d in destinations) NavigationRailDestination(icon: icon(d.$1, d.$4), selectedIcon: icon(d.$2, d.$4), label: Text(d.$3)),
            ],
          ),
          const VerticalDivider(width: 1),
          Expanded(child: body),
        ]),
      );
    }
    // The bar stays white with the green pill (mockup), also in dark mode.
    final t = AppTheme.light();
    return Scaffold(
      // After login: once, ask to verify the email (or add one).
      body: body,
      bottomNavigationBar: DecoratedBox(
        decoration: BoxDecoration(
          color: t.colorScheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.08), blurRadius: 18, offset: const Offset(0, -4))],
        ),
        child: ClipRRect(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          child: NavigationBarTheme(
            data: NavigationBarThemeData(
              backgroundColor: t.colorScheme.surface,
              surfaceTintColor: Colors.transparent,
              indicatorColor: Brand.green,
              indicatorShape: const StadiumBorder(),
              iconTheme: WidgetStateProperty.resolveWith(
                (s) => IconThemeData(color: s.contains(WidgetState.selected) ? Colors.white : t.colorScheme.onSurfaceVariant, size: 24),
              ),
              labelTextStyle: WidgetStateProperty.resolveWith(
                // Five items: a little smaller so "Assistance" stays on one line.
                (s) => t.textTheme.labelMedium?.copyWith(
                  fontSize: 11,
                  letterSpacing: 0,
                  color: s.contains(WidgetState.selected) ? Brand.greenDeep : t.colorScheme.onSurfaceVariant,
                  fontWeight: s.contains(WidgetState.selected) ? FontWeight.w800 : FontWeight.w600,
                ),
              ),
            ),
            child: NavigationBar(
              height: 72,
              selectedIndex: selected,
              onDestinationSelected: go,
              destinations: [
                for (final d in destinations) NavigationDestination(icon: icon(d.$1, d.$4), selectedIcon: icon(d.$2, d.$4), label: d.$3),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Round green QR button in the middle of the bottom bar.
class _ScanButton extends StatelessWidget {
  const _ScanButton();

  @override
  Widget build(BuildContext context) => Container(
        key: scanButtonKey,
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          gradient: const LinearGradient(colors: [Brand.green, Brand.greenDeep], begin: Alignment.topLeft, end: Alignment.bottomRight),
          shape: BoxShape.circle,
          boxShadow: [BoxShadow(color: Brand.green.withValues(alpha: 0.35), blurRadius: 10, offset: const Offset(0, 3))],
        ),
        child: const Icon(Icons.qr_code_scanner_rounded, color: Colors.white, size: 24),
      );
}
