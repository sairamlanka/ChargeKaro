import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart' show ConnectorType;
import 'package:shared_ui/shared_ui.dart';

import '../../data/location_service.dart';
import '../../data/models.dart';
import '../../l10n/l10n.dart';
import '../../state/booking_flow.dart';
import '../../state/providers.dart';
import '../../state/search.dart';
import '../booking/reserve.dart';
import '../common/brand_header.dart';
import '../common/fallback.dart';
import '../common/format.dart';
import '../common/map_view.dart';
import '../assist/assist_entry.dart';
import '../bookings/booking_widgets.dart';
import '../common/widgets.dart';
import 'connector_sheet.dart';
import 'filter_sheet.dart';
import 'mode_switching.dart';

/// Home and search results in one place: plan a trip (stations along the
/// route) or use the current location (stations nearby), then browse them
/// as a list or on a map. No sign-in is ever asked for here.
class ExploreScreen extends ConsumerWidget {
  const ExploreScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => ExploreLook(child: Consumer(builder: (context, ref, _) => _body(context, ref)));

  Widget _body(BuildContext context, WidgetRef ref) {
    // Loads the connector list early: names of newly approved connectors.
    ref.watch(connectorTypesProvider);
    final search = ref.watch(searchProvider);
    final hasResults = search.active;
    if (hasResults && search.view == ViewMode.map && search.result?.value != null && search.result!.value!.inServiceArea) {
      final anchor = search.anchor!;
      return Scaffold(
        body: Column(
          children: [
            const _Hero(compact: true),
            const _ResultsToolbar(),
            Expanded(
              child: StationsMap(
                stations: search.visible(DateTime.now()),
                driving: search.driving,
                centerLat: anchor.latitude,
                centerLng: anchor.longitude,
                radiusKm: search.rangeKm,
                route: search.trip?.plan?.path,
                showUserDot: search.isNearby,
                onOpen: (s) => context.push(stationStartPath(s.id, advance: ref.read(advanceBookingProvider))),
                onShowList: () => ref.read(searchProvider.notifier).setView(ViewMode.list),
              ),
            ),
          ],
        ),
      );
    }
    Future<void> refresh() async {
      if (hasResults) await ref.read(searchProvider.notifier).refresh();
      ref.invalidate(myBookingsProvider);
    }

    if (hasResults) {
      // Stations found: only the header, the search card and Route / Near Me
      // / Plug-in stay at the top. The route choice, filters and stations
      // scroll together below them.
      return Scaffold(
        body: Column(
          children: [
            const _Hero(compact: true),
            Expanded(
              child: RefreshIndicator(
                onRefresh: refresh,
                child: CustomScrollView(
                  key: const ValueKey('explore-results-scroll'),
                  slivers: [
                    const SliverToBoxAdapter(child: _ResultsToolbar()),
                    const SliverToBoxAdapter(child: NearMeAutoStart()),
                    // While browsing results only an open roadside request is shown.
                    const SliverToBoxAdapter(child: AssistEntryCard(onlyWhenOpen: true)),
                    if (search.locationProblem != null) SliverToBoxAdapter(child: _LocationProblemCard(problem: search.locationProblem!)),
                    const SliverToBoxAdapter(child: WhatsAppPromptCard()),
                    const SliverToBoxAdapter(child: _NextBookingBanner()),
                    const _ResultsList(),
                    if (search.isTrip && search.trip?.plan != null) const SliverToBoxAdapter(child: _PlanStopsLink()),
                    const SliverToBoxAdapter(child: SizedBox(height: 32)),
                  ],
                ),
              ),
            ),
          ],
        ),
      ).withStatusBarShield();
    }
    return Scaffold(
      body: RefreshIndicator(
        onRefresh: refresh,
        child: CustomScrollView(
          slivers: [
            const SliverToBoxAdapter(child: _Hero()),
            const SliverToBoxAdapter(child: NearMeAutoStart()),
            const SliverToBoxAdapter(child: AssistEntryCard(onlyWhenOpen: false)),
            if (search.locationProblem != null) SliverToBoxAdapter(child: _LocationProblemCard(problem: search.locationProblem!)),
            const SliverToBoxAdapter(child: WhatsAppPromptCard()),
            const SliverToBoxAdapter(child: _StartSections()),
            const SliverToBoxAdapter(child: SizedBox(height: 32)),
          ],
        ),
      ),
      // Content scrolling up never shows under the status bar.
    ).withStatusBarShield();
  }
}

/// Explore header: photo, logo, notifications, Find My Booking, the
/// headline for the current search, then the search card and the mode bar.
class _Hero extends ConsumerWidget {
  const _Hero({this.compact = false});
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final search = ref.watch(searchProvider);
    final route = search.mode == SearchMode.route;
    const green = TextStyle(color: headlineGreen);
    return BrandHero(
      photo: compact ? null : (route ? 'assets/images/explore_hero.png' : 'assets/images/near_me_hero.png'),
      photoHeight: compact ? 120 : 262,
      headline: compact
          ? null
          : route
          ? TextSpan(
              children: [
                TextSpan(text: l(K.heroFind)),
                TextSpan(text: l(K.heroEvChargers), style: green),
                TextSpan(text: '\n${l(K.heroOnRoute)}'),
              ],
            )
          : TextSpan(
              children: [
                TextSpan(text: l(K.heroFindEvChargers)),
                TextSpan(text: '\n${l(K.heroNearYou)}', style: green),
              ],
            ),
      subtitle: compact ? null : (route ? l(K.heroSubtitleAssist) : l(K.heroSubtitleNear)),
      children: [
        Entrance(index: 2, child: route ? const _RouteSearchCard() : const _NearbySearchCard()),
        const SizedBox(height: 12),
        Entrance(
          index: 3,
          child: ExploreModeTabs(mode: search.mode, onChanged: ref.read(searchProvider.notifier).setMode),
        ),
        const SizedBox(height: 4),
      ],
    );
  }
}

/// Along My Route: "Plan charging stops" as a small link after the list.
class _PlanStopsLink extends StatelessWidget {
  const _PlanStopsLink();

  @override
  Widget build(BuildContext context) => Center(
    child: TextButton.icon(
      style: TextButton.styleFrom(foregroundColor: ExploreColors.greenDark),
      onPressed: () => context.push('/trip-plan'),
      icon: const Icon(Icons.ev_station_rounded, size: 18),
      label: Text(context.l(K.planStops)),
    ),
  );
}

/// White search card (radius 24, soft shadow) shared by both modes.
class _SearchCard extends StatelessWidget {
  const _SearchCard({required this.top, required this.stats, required this.action});
  final Widget top;
  final Widget stats;
  final Widget action;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: BoxDecoration(
        color: ExploreColors.card,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [BoxShadow(color: const Color(0xFF0B1E3B).withValues(alpha: 0.14), blurRadius: 24, offset: const Offset(0, 10))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          top,
          const Divider(height: 18, color: Color(0xFFE5E7EB)),
          // Stats and button on one row; only very small phones stack them.
          if (MediaQuery.sizeOf(context).width < 330)
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [stats, const SizedBox(height: 10), action])
          else
            Row(
              children: [
                Expanded(flex: 11, child: stats),
                const SizedBox(width: 8),
                Flexible(flex: 10, child: action),
              ],
            ),
        ],
      ),
    );
  }
}

/// Green pin, small grey label, bold value; the whole tile is tappable.
class _PlaceTile extends StatelessWidget {
  const _PlaceTile({required this.label, required this.value, required this.onTap, this.placeholder = false});
  final String label;
  final String value;
  final VoidCallback onTap;
  final bool placeholder;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            const Icon(Icons.location_on_rounded, color: ExploreColors.green, size: 22),
            const SizedBox(width: 6),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(label, style: t.textTheme.labelSmall?.copyWith(color: ExploreColors.muted)),
                  if (value.length <= 16)
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        value,
                        maxLines: 1,
                        style: placeholder
                            ? t.textTheme.bodyMedium?.copyWith(color: ExploreColors.muted)
                            : t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800, color: ExploreColors.ink),
                      ),
                    )
                  else
                    Text(
                      value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: placeholder
                          ? t.textTheme.bodyMedium?.copyWith(color: ExploreColors.muted)
                          : t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800, color: ExploreColors.ink),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Grey pill with up to three icon + value items split by thin dividers.
class _StatsPill extends StatelessWidget {
  const _StatsPill(this.items);
  final List<(IconData, String)> items;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Container(
      height: 42,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(color: ExploreColors.grey, borderRadius: BorderRadius.circular(21)),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (i, (icon, text)) in items.indexed) ...[
              if (i > 0) Container(width: 1, height: 16, margin: const EdgeInsets.symmetric(horizontal: 7), color: const Color(0xFFD1D5DB)),
              Icon(icon, size: 15, color: ExploreColors.ink),
              const SizedBox(width: 4),
              Text(
                text,
                maxLines: 1,
                style: t.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700, color: ExploreColors.ink, fontSize: 13),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Big green pill button (brand gradient).
class _GreenPillButton extends StatelessWidget {
  const _GreenPillButton({required this.label, required this.icon, required this.onPressed, this.busy = false});
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Opacity(
      opacity: onPressed == null ? 0.6 : 1,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: ExploreColors.greenGradient,
          borderRadius: BorderRadius.circular(22),
          boxShadow: [BoxShadow(color: const Color(0xFF16A34A).withValues(alpha: 0.35), blurRadius: 12, offset: const Offset(0, 4))],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(22),
            onTap: busy ? null : onPressed,
            child: SizedBox(
              height: 44,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    busy
                        ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                        : Icon(icon, color: Colors.white, size: 20),
                    const SizedBox(width: 8),
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          label,
                          maxLines: 1,
                          style: t.textTheme.labelLarge?.copyWith(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 13),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

int? _stationCount(SearchState s) => s.result?.value == null ? null : s.visible(DateTime.now()).length;

class _RouteSearchCard extends ConsumerWidget {
  const _RouteSearchCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final s = ref.watch(searchProvider);
    final trip = s.trip;
    final plan = trip?.plan;
    final count = s.isTrip ? _stationCount(s) : null;
    void open() => context.push('/route-search');
    return _SearchCard(
      top: Row(
        children: [
          Expanded(
            child: _PlaceTile(
              label: l(K.fromLabel),
              value: trip == null ? l(K.yourLocation) : (trip.from.fromDevice ? l(K.yourLocation) : trip.from.label),
              onTap: open,
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Material(
              color: t.colorScheme.surface,
              shape: CircleBorder(side: BorderSide(color: t.colorScheme.outlineVariant)),
              child: IconButton(
                key: const ValueKey('swap-trip'),
                tooltip: l(K.swapPlaces),
                visualDensity: VisualDensity.compact,
                onPressed: trip == null ? null : () => ref.read(searchProvider.notifier).setTrip(trip.to, trip.from),
                icon: const Icon(Icons.swap_vert_rounded),
              ),
            ),
          ),
          Container(width: 1, height: 36, color: t.colorScheme.outlineVariant),
          const SizedBox(width: 8),
          Expanded(
            child: _PlaceTile(label: l(K.toLabel), value: trip == null ? l(K.tripSearchHint) : trip.to.label, placeholder: trip == null, onTap: open),
          ),
        ],
      ),
      stats: plan == null
          ? Text(l(K.tripStatsHint), style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant))
          : _StatsPill([
              (Icons.straighten_rounded, '${plan.distanceKm.toStringAsFixed(0)} km'),
              (Icons.schedule_rounded, f.duration(Duration(minutes: plan.durationMinutes))),
              if (count != null && MediaQuery.sizeOf(context).width >= 400) (Icons.ev_station_rounded, l(K.stationsCount, {'n': count})),
            ]),
      action: _GreenPillButton(
        label: l(K.findChargers),
        icon: Icons.search_rounded,
        busy: s.isTrip && s.result?.isLoading == true,
        onPressed: trip == null ? open : () => ref.read(searchProvider.notifier).refresh(),
      ),
    );
  }
}

class _NearbySearchCard extends ConsumerWidget {
  const _NearbySearchCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final t = Theme.of(context);
    final search = ref.watch(searchProvider);
    final origin = search.origin;
    final locating = search.locating == LocatingState.locating;
    // The device spot is named by a reverse lookup ("LB Nagar, Hyderabad").
    final area = origin != null && origin.fromDevice ? ref.watch(areaNameProvider((origin.latitude, origin.longitude))).value : null;
    final place = origin == null ? l(K.locationNotSet) : (origin.fromDevice ? (area ?? l(K.yourLocation)) : origin.label);
    Future<void> locate() async {
      // A first search asks for the connector once; refreshing keeps it.
      if (origin?.fromDevice != true && !ref.read(localStoreProvider).connectorAsked() && !await askConnector(context, ref)) return;
      final search = ref.read(searchProvider.notifier);
      await search.useCurrentLocation();
      if (ref.read(searchProvider).locationProblem == LocationProblem.servicesOff) await search.turnOnLocation();
    }

    return Container(
      height: 60,
      padding: const EdgeInsets.only(left: 14, right: 8),
      decoration: BoxDecoration(
        color: ExploreColors.card,
        borderRadius: BorderRadius.circular(30),
        boxShadow: [BoxShadow(color: const Color(0xFF0B1E3B).withValues(alpha: 0.14), blurRadius: 24, offset: const Offset(0, 10))],
      ),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              key: const ValueKey('near-place'),
              borderRadius: BorderRadius.circular(20),
              onTap: () => context.push('/pick-location'),
              child: Row(
                children: [
                  const Icon(Icons.location_on_rounded, color: ExploreColors.green, size: 24),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      place,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: origin == null ? ExploreColors.muted : ExploreColors.ink,
                        fontSize: 15,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            flex: 0,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 170),
              child: Material(
                color: ExploreColors.greenSoft,
                shape: const StadiumBorder(),
                child: InkWell(
                  key: const ValueKey('update-location'),
                  customBorder: const StadiumBorder(),
                  onTap: locating ? null : locate,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        locating
                            ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2, color: ExploreColors.greenDark))
                            : const Icon(Icons.my_location_rounded, size: 18, color: ExploreColors.greenDark),
                        const SizedBox(width: 6),
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              locating ? l(K.locating) : (origin?.fromDevice == true ? l(K.updateMyLocation) : l(K.findNearbyStations)),
                              maxLines: 1,
                              style: t.textTheme.labelLarge?.copyWith(color: ExploreColors.greenDark, fontWeight: FontWeight.w700, fontSize: 13),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// White rounded bar: Along My Route | Near Me, then the Advance switch
/// (on: book a time ahead; off: walk-in, charge now). The selected search
/// is a filled green pill. The map has its own tab in the bottom bar.
class ExploreModeTabs extends ConsumerWidget {
  const ExploreModeTabs({super.key, required this.mode, required this.onChanged});
  final SearchMode mode;
  final ValueChanged<SearchMode> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final t = Theme.of(context);
    Widget tab({required bool selected, required IconData icon, required String label, required VoidCallback? onTap, int flex = 4}) {
      return Expanded(
        flex: flex,
        child: Semantics(
          selected: selected,
          button: true,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(22),
              onTap: onTap,
              child: AnimatedContainer(
                duration: Motion.fast,
                height: 44,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                decoration: BoxDecoration(gradient: selected ? ExploreColors.greenGradient : null, borderRadius: BorderRadius.circular(22)),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(icon, size: 16, color: selected ? Colors.white : (onTap == null ? t.disabledColor : ExploreColors.ink)),
                    const SizedBox(width: 5),
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          label,
                          maxLines: 1,
                          style: t.textTheme.labelLarge?.copyWith(
                            color: selected ? Colors.white : (onTap == null ? t.disabledColor : ExploreColors.ink),
                            fontWeight: FontWeight.w700,
                            fontSize: 13.5,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    final shadow = [BoxShadow(color: Colors.black.withValues(alpha: 0.06), blurRadius: 12, offset: const Offset(0, 4))];
    return Row(children: [
      Expanded(
        child: Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(color: t.colorScheme.surface, borderRadius: BorderRadius.circular(26), boxShadow: shadow),
          child: Row(
            children: [
              tab(
                selected: mode == SearchMode.route,
                icon: Icons.alt_route_rounded,
                label: l(K.modeRoute),
                onTap: () => onChanged(SearchMode.route),
                flex: 1,
              ),
              tab(
                selected: mode == SearchMode.nearby,
                icon: Icons.my_location_rounded,
                label: l(K.modeLive),
                onTap: () => onChanged(SearchMode.nearby),
                flex: 1,
              ),
            ],
          ),
        ),
      ),
      const SizedBox(width: 8),
      const AdvanceToggle(),
    ]);
  }
}

/// "Plug-in" with a switch whose thumb is a plug, next to Route | Near Me.
/// On: plug in now (walk-in: pick a connector, how much to charge, pay and
/// charge now). Off: book a time ahead (pick a connector, then a time).
/// Stored as advanceBookingProvider (advance = Plug-in off), remembered on
/// the device.
/// How long the "Switching…" card shows when Plug-in is turned on or off.
const switchModeDelay = Duration(milliseconds: 1300);

bool _switching = false;

class AdvanceToggle extends ConsumerWidget {
  const AdvanceToggle({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final t = Theme.of(context);
    final advance = ref.watch(advanceBookingProvider);
    // The switch shows Plug-in (walk-in), the opposite of advance booking.
    final on = !advance;
    // A short pause with a "Switching…" card, so the change of mode is
    // seen (and a second tap can't flip it straight back).
    Future<void> set(bool plugIn) async {
      if (_switching) return;
      _switching = true;
      final v = !plugIn;
      final ctrl = ref.read(advanceBookingProvider.notifier);
      final messenger = ScaffoldMessenger.maybeOf(context);
      final nav = Navigator.of(context, rootNavigator: true);
      messenger?.hideCurrentSnackBar();
      unawaited(showGeneralDialog<void>(
        context: context,
        barrierDismissible: false,
        barrierColor: Colors.transparent,
        transitionDuration: const Duration(milliseconds: 180),
        transitionBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: child),
        pageBuilder: (_, _, _) => ModeSwitchingOverlay(advance: v, duration: switchModeDelay),
      ));
      try {
        await Future<void>.delayed(switchModeDelay);
        await ctrl.set(v);
      } finally {
        if (nav.mounted && nav.canPop()) nav.pop();
        _switching = false;
      }
      messenger?.showSnackBar(SnackBar(duration: const Duration(seconds: 2), content: Text(v ? l(K.advanceOnNote) : l(K.advanceOffNote))));
    }

    final ink = on ? Brand.greenDeep : ExploreColors.ink;
    return Tooltip(
      message: l(K.advanceToggleHint),
      child: Semantics(
        toggled: on,
        label: l(K.advanceToggle),
        child: Material(
          color: on ? const Color(0xFFDCFCE7) : t.colorScheme.surface,
          borderRadius: BorderRadius.circular(26),
          elevation: 0,
          child: InkWell(
            key: const ValueKey('advance-toggle'),
            borderRadius: BorderRadius.circular(26),
            onTap: () => set(!on),
            child: Container(
              height: 52,
              padding: const EdgeInsets.only(left: 12, right: 6),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(26),
                boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.06), blurRadius: 12, offset: const Offset(0, 4))],
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.ev_station_rounded, size: 18, color: ink),
                const SizedBox(width: 5),
                Text(l(K.advanceToggle), style: t.textTheme.labelLarge?.copyWith(color: ink, fontWeight: FontWeight.w700, fontSize: 13.5)),
                const SizedBox(width: 6),
                PlugSwitch(value: on, onChanged: set),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// A switch whose round thumb carries a plug: plugged in (green track,
/// thumb on the right, plug icon) when on, unplugged (grey track, thumb on
/// the left, power-off plug icon) when off.
class PlugSwitch extends StatelessWidget {
  const PlugSwitch({super.key, required this.value, required this.onChanged});
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: const ValueKey('plug-switch'),
      onTap: () => onChanged(!value),
      child: AnimatedContainer(
        duration: Motion.fast,
        width: 50,
        height: 30,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(color: value ? Brand.green : const Color(0xFFCBD5E1), borderRadius: BorderRadius.circular(15)),
        child: AnimatedAlign(
          duration: Motion.fast,
          curve: Curves.easeOut,
          alignment: value ? Alignment.centerRight : Alignment.centerLeft,
          child: Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              color: Colors.white,
              shape: BoxShape.circle,
              boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.15), blurRadius: 3, offset: const Offset(0, 1))],
            ),
            child: Icon(
              value ? Icons.power_rounded : Icons.power_off_rounded,
              size: 16,
              color: value ? Brand.greenDeep : const Color(0xFF64748B),
            ),
          ),
        ),
      ),
    );
  }
}

class _LocationProblemCard extends ConsumerWidget {
  const _LocationProblemCard({required this.problem});
  final LocationProblem problem;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final loc = ref.read(locationServiceProvider);
    final notifier = ref.read(searchProvider.notifier);
    final (icon, title, body, actions) = switch (problem) {
      LocationProblem.servicesOff => (
        Icons.location_disabled_rounded,
        l(K.locOffTitle),
        l(K.locOffBody),
        [FallbackAction(l(K.turnOnLocation), notifier.turnOnLocation, icon: Icons.settings_rounded, primary: true)],
      ),
      LocationProblem.denied => (
        Icons.location_off_rounded,
        l(K.locDeniedTitle),
        l(K.locDeniedBody),
        [FallbackAction(l(K.allowLocation), notifier.useCurrentLocation, icon: Icons.my_location_rounded, primary: true)],
      ),
      LocationProblem.deniedForever => (
        Icons.location_off_rounded,
        l(K.locBlockedTitle),
        l(K.locBlockedBody),
        [FallbackAction(l(K.openSettings), () => loc.openAppSettings(), icon: Icons.settings_rounded, primary: true)],
      ),
      LocationProblem.timeout || LocationProblem.unavailable => (
        Icons.gps_not_fixed_rounded,
        l(K.locUnknownTitle),
        l(K.locUnknownBody),
        [FallbackAction(l(K.tryAgain), notifier.useCurrentLocation, icon: Icons.refresh_rounded, primary: true)],
      ),
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Card(
            child: Stack(
              children: [
                FallbackView(
                  compact: true,
                  icon: icon,
                  title: title,
                  message: body,
                  tone: StatusTone.warning,
                  actions: [
                    ...actions,
                    FallbackAction(l(K.chooseLocationInstead), () => context.push('/pick-location'), icon: Icons.edit_location_alt_outlined),
                    FallbackAction(l(K.searchByRoute), () {
                      notifier.setMode(SearchMode.route);
                      context.push('/route-search');
                    }, icon: Icons.alt_route_rounded),
                  ],
                ),
                Positioned(
                  right: 4,
                  top: 4,
                  child: IconButton(tooltip: l(K.dismiss), onPressed: notifier.dismissLocationProblem, icon: const Icon(Icons.close_rounded)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ResultsToolbar extends ConsumerWidget {
  const _ResultsToolbar();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final s = ref.watch(searchProvider);
    final n = ref.read(searchProvider.notifier);
    final origin = s.isNearby ? s.origin : null;
    final trip = s.isTrip ? s.trip : null;
    final loc = origin?.location;
    final now = DateTime.now();
    final routes = trip?.routes ?? const <RoutePlan>[];
    final result = s.result?.value;
    final count = result == null ? null : s.visible(now).length;
    String sortLabel(SortOrder o) => switch (o) {
      SortOrder.bestStop => l(K.sortBestStop),
      SortOrder.nearest => trip != null ? l(K.sortAlongRoute) : l(K.sortNearest),
      SortOrder.earliestSlot => l(K.sortEarliest),
      SortOrder.lowestFee => l(K.sortLowestFee),
      SortOrder.mostAvailable => l(K.sortMostAvailable),
    };
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (loc != null && (loc.isApproximate || loc.lastKnown || loc.isStale(now)))
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Pill(
                      loc.lastKnown || loc.isStale(now)
                          ? l(K.locStale, {'when': f.ago(loc.timestamp, now)})
                          : l(K.locApproximate, {'m': loc.accuracyMeters.round()}),
                      icon: Icons.gps_not_fixed_rounded,
                      tone: StatusTone.warning,
                    ),
                  ),
                ),
              if (routes.length > 1) ...[
                const SizedBox(height: 10),
                Text(l(K.chooseRoute), style: t.textTheme.labelLarge),
                const SizedBox(height: 4),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final (i, r) in routes.indexed)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            avatar: const Icon(Icons.alt_route_rounded, size: 16),
                            label: Text(
                              l(K.routeOption, {'n': i + 1, 'km': r.distanceKm.toStringAsFixed(0), 'time': f.duration(Duration(minutes: r.durationMinutes))}),
                            ),
                            selected: trip!.selected == i,
                            onSelected: (_) => n.selectRoute(i),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 12),
              // Connector, distance and sort fit on one row at 360 dp; the
              // square button at the end opens the advanced filters.
              Row(
                children: [
                  Expanded(
                    child: _ConnectorPill(connector: s.filters.connectors.singleOrNull, onTap: () => askConnector(context, ref)),
                  ),
                  const SizedBox(width: 6),
                  _DropPill<double>(
                    key: const ValueKey('radius-pill'),
                    icon: Icons.location_on_outlined,
                    label: l(K.radiusKm, {'km': _km(s.rangeKm)}),
                    tooltip: l(K.radiusLabel),
                    value: s.rangeKm,
                    options: [
                      for (final r in s.rangeOptions) (r, l(K.radiusKm, {'km': _km(r)})),
                    ],
                    onSelected: n.setRange,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 104),
                      child: _DropPill<SortOrder>(
                        key: const ValueKey('sort-pill'),
                        icon: Icons.swap_vert_rounded,
                        label: sortLabel(s.effectiveSort),
                        tooltip: l(K.sortBy),
                        value: s.effectiveSort,
                        options: [
                          for (final o in SortOrder.values)
                            if (trip != null || o != SortOrder.bestStop) (o, sortLabel(o)),
                        ],
                        onSelected: n.setSort,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  _FilterButton(
                    tooltip: l(K.filters),
                    // The connector has its own pill; the badge counts the rest.
                    count: s.filters.count - s.filters.connectors.length,
                    onTap: () => showFilterSheet(context, ref),
                  ),
                ],
              ),
              if (result != null && result.truncated)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Pill(l(K.moreStationsNote, {'n': result.stations.length, 'total': result.totalFound}), icon: Icons.info_outline_rounded),
                ),
              if (s.refreshFailed && s.result?.value != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Pill(l(K.refreshFailed, {'when': f.ago(s.result!.value!.generatedAt, now)}), icon: Icons.cloud_off_rounded, tone: StatusTone.warning),
                ),
              const SizedBox(height: 16),
              // Section header: count on the left, map link on the right.
              Row(
                children: [
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        count == null ? l(K.chargingStations) : l(K.chargingStationsCount, {'n': count}),
                        style: t.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800, color: ExploreColors.ink, fontSize: 20),
                        maxLines: 1,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    key: const ValueKey('view-on-map'),
                    style: TextButton.styleFrom(foregroundColor: ExploreColors.greenDark, visualDensity: VisualDensity.compact),
                    onPressed: () => n.setView(s.view == ViewMode.map ? ViewMode.list : ViewMode.map),
                    icon: Icon(s.view == ViewMode.map ? Icons.view_agenda_outlined : Icons.location_on_rounded, size: 18, color: ExploreColors.green),
                    label: Text(s.view == ViewMode.map ? l(K.listView) : l(K.viewOnMap), style: const TextStyle(fontWeight: FontWeight.w700)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "5 km", or "0.5 km" for the smallest settings.
String _km(double km) => km == km.roundToDouble() ? km.toStringAsFixed(0) : km.toStringAsFixed(1);

/// White rounded pill that opens a menu ("Within 5 km ▾", "Sort: … ▾").
class _DropPill<T> extends StatelessWidget {
  const _DropPill({
    super.key,
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.value,
    required this.options,
    required this.onSelected,
  });
  final IconData icon;
  final String label;
  final String tooltip;
  final T value;
  final List<(T, String)> options;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return PopupMenuButton<T>(
      tooltip: tooltip,
      initialValue: value,
      onSelected: onSelected,
      itemBuilder: (_) => [for (final (v, text) in options) PopupMenuItem(value: v, child: Text(text))],
      child: _PillShell(
        color: Colors.white,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600, color: ExploreColors.ink, fontSize: 13),
              ),
            ),
            const Icon(Icons.expand_more_rounded, size: 18, color: ExploreColors.ink),
          ],
        ),
      ),
    );
  }
}

class _PillShell extends StatelessWidget {
  const _PillShell({required this.color, required this.child});
  final Color color;
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    height: 42,
    padding: const EdgeInsets.symmetric(horizontal: 10),
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(21),
      boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 8, offset: const Offset(0, 2))],
    ),
    child: child,
  );
}

/// Light-green "All Connectors ▾" / "CCS2 ▾": opens the connector question.
class _ConnectorPill extends StatelessWidget {
  const _ConnectorPill({required this.connector, required this.onTap});
  final ConnectorType? connector;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= 76;
        return InkWell(
          key: const ValueKey('connector-pill'),
          borderRadius: BorderRadius.circular(21),
          onTap: onTap,
          child: _PillShell(
            color: ExploreColors.greenSoft,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // The car icon only when there is room for it and the name.
                if (wide) ...[const Icon(Icons.directions_car_filled_outlined, size: 17, color: ExploreColors.greenDark), const SizedBox(width: 4)],
                Flexible(
                  child: Text(
                    connector?.label ?? context.l(K.allConnectors),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.textTheme.labelLarge?.copyWith(color: ExploreColors.greenDark, fontWeight: FontWeight.w800, fontSize: 13),
                  ),
                ),
                const Icon(Icons.expand_more_rounded, size: 18, color: ExploreColors.greenDark),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Square filter button (tune icon) with a green count badge: opens the
/// advanced Filters sheet.
class _FilterButton extends StatelessWidget {
  const _FilterButton({required this.tooltip, required this.count, required this.onTap});
  final String tooltip;
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: InkWell(
      key: const ValueKey('filters-pill'),
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Badge(
        isLabelVisible: count > 0,
        label: Text('$count'),
        backgroundColor: ExploreColors.green,
        offset: const Offset(-2, -4),
        child: Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 8, offset: const Offset(0, 2))],
          ),
          child: const Icon(Icons.tune_rounded, size: 20, color: ExploreColors.greenDark),
        ),
      ),
    ),
  );
}

class _ResultsList extends ConsumerWidget {
  const _ResultsList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final s = ref.watch(searchProvider);
    final n = ref.read(searchProvider.notifier);
    final result = s.result;
    Widget box(Widget child) => SliverToBoxAdapter(
      child: Center(
        child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 720), child: child),
      ),
    );
    final onTrip = s.isTrip;
    // Look somewhere else: a different trip, or plan one after a nearby search.
    final elsewhere = FallbackAction(onTrip ? l(K.changeRoute) : l(K.searchByRoute), () {
      n.setMode(SearchMode.route);
      context.push('/route-search');
    }, icon: Icons.alt_route_rounded);
    final bigger = s.rangeOptions.where((r) => r > s.rangeKm).toList();
    final widen = bigger.isEmpty
        ? null
        : FallbackAction(l(K.widenTo, {'km': _km(bigger.first)}), () => n.setRange(bigger.first), icon: Icons.zoom_out_map_rounded, primary: true);

    if (result == null || (result.isLoading && !result.hasValue)) {
      return box(const SizedBox(height: 420, child: SlowLoading()));
    }
    if (result.hasError && !result.hasValue) {
      return box(FailureView(error: result.error!, onRetry: n.refresh, compact: true, extra: [elsewhere]));
    }
    final data = result.value!;
    if (!data.inServiceArea) {
      return box(
        FallbackView(
          compact: true,
          icon: Icons.public_off_rounded,
          title: l(K.outsideAreaTitle),
          message: l(K.outsideAreaBody),
          actions: [FallbackAction(elsewhere.label, elsewhere.onPressed, icon: elsewhere.icon, primary: true)],
        ),
      );
    }
    if (data.stations.isEmpty) {
      return box(
        FallbackView(
          compact: true,
          icon: Icons.ev_station_outlined,
          title: onTrip ? l(K.noRouteStationsTitle, {'km': _km(s.rangeKm)}) : l(K.noStationsTitle, {'km': _km(s.rangeKm)}),
          message: onTrip ? l(K.noRouteStationsBody) : l(K.noStationsBody),
          actions: [?widen, elsewhere],
        ),
      );
    }
    final visible = s.visible(DateTime.now());
    if (visible.isEmpty && !data.stations.any((x) => s.isOpenFor(x, DateTime.now()))) {
      return box(
        FallbackView(
          compact: true,
          icon: Icons.nightlight_round,
          title: l(K.noOpenStationsTitle),
          message: l(K.noOpenStationsBody),
          actions: [?widen, elsewhere],
        ),
      );
    }
    if (visible.isEmpty) {
      return box(
        FallbackView(
          compact: true,
          icon: Icons.filter_alt_off_rounded,
          title: l(K.noFilterMatchTitle),
          message: l(K.noFilterMatchBody, {'n': data.stations.length}),
          actions: [FallbackAction(l(K.clearFilters), n.clearFilters, icon: Icons.clear_all_rounded, primary: true)],
        ),
      );
    }
    final noneBookable = visible.every((x) => !x.bookable);
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      sliver: SliverList.list(
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 6),
                  if (noneBookable)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Card(
                        child: ListTile(
                          leading: const Icon(Icons.info_outline_rounded),
                          title: Text(l(K.noneBookableTitle)),
                          subtitle: Text(l(K.noneBookableBody)),
                        ),
                      ),
                    ),
                  for (final (i, st) in visible.indexed)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Entrance(
                        index: i,
                        child: StationCard(
                          station: st,
                          driving: s.driving[st.id],
                          arriveAt: s.arrival(st, DateTime.now()),
                          onOpen: () => context.push(stationStartPath(st.id, advance: ref.read(advanceBookingProvider))),
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(l(K.availabilityDisclaimer), style: Theme.of(context).textTheme.bodySmall),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Station, location, date and time of the next booking, one per line.
String _nextBookingLines(CustomerBooking b, RFmt f) => [b.stationName, if (b.stationArea.isNotEmpty) b.stationArea, f.slot(b.startAt, b.endAt)].join('\n');

/// A signed-in customer's next booking stays at the top of home, above the
/// station list: just the station, where it is, and the date and time.
/// On the first open of Explore in an app session: Near Me starts by itself.
/// The first time ever it asks "Which charger do you need?" (No idea / show
/// all is fine) and explains why location is needed, then asks for it. A
/// refusal shows the existing "Location not allowed" help with "Choose a
/// location instead".
class NearMeAutoStart extends ConsumerStatefulWidget {
  const NearMeAutoStart({super.key});

  @override
  ConsumerState<NearMeAutoStart> createState() => _NearMeAutoStartState();
}

final _nearMeStartedProvider = NotifierProvider<_StartedFlag, bool>(_StartedFlag.new);

class _StartedFlag extends Notifier<bool> {
  @override
  bool build() => false;
  void set() => state = true;
}

class _NearMeAutoStartState extends ConsumerState<NearMeAutoStart> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  Future<void> _start() async {
    if (!mounted || !ref.read(autoNearMeProvider) || ref.read(_nearMeStartedProvider)) return;
    ref.read(_nearMeStartedProvider.notifier).set();
    final s = ref.read(searchProvider);
    if (s.mode != SearchMode.nearby || s.origin != null || s.locating == LocatingState.locating) return;
    final store = ref.read(localStoreProvider);
    if (!store.connectorAsked()) {
      final picked = await askConnector(context, ref);
      if (!picked) await store.setConnectorChoice(null);
      if (!mounted) return;
    }
    if (!store.locationExplained()) {
      final answer = await showModalBottomSheet<String>(context: context, useSafeArea: true, showDragHandle: true, builder: (ctx) => const _LocationWhySheet());
      await store.setLocationExplained();
      if (!mounted) return;
      if (answer == 'pick') {
        unawaited(context.push('/pick-location'));
        return;
      }
      if (answer != 'allow') return;
    }
    final search = ref.read(searchProvider.notifier);
    await search.useCurrentLocation();
    // Location turned off on the phone: go straight to turning it on
    // instead of waiting for another tap on "Turn on location".
    if (mounted && ref.read(searchProvider).locationProblem == LocationProblem.servicesOff) await search.turnOnLocation();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

class _LocationWhySheet extends StatelessWidget {
  const _LocationWhySheet();

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Icon(Icons.near_me_rounded, size: 40, color: t.colorScheme.primary),
          const SizedBox(height: 12),
          Text(l(K.locationWhyTitle), textAlign: TextAlign.center, style: t.textTheme.titleLarge),
          const SizedBox(height: 8),
          Text(l(K.locationWhyBody), textAlign: TextAlign.center),
          const SizedBox(height: 20),
          FilledButton.icon(
            key: const ValueKey('location-allow'),
            onPressed: () => Navigator.pop(context, 'allow'),
            icon: const Icon(Icons.my_location_rounded),
            label: Text(l(K.allowLocation)),
          ),
          TextButton(key: const ValueKey('location-pick'), onPressed: () => Navigator.pop(context, 'pick'), child: Text(l(K.chooseLocationInstead))),
        ],
      ),
    );
  }
}

/// Signed-in customers who have not turned on WhatsApp: a one-time card
/// offering it. Closing it hides it for good; Profile keeps the switch.
class WhatsAppPromptCard extends ConsumerStatefulWidget {
  const WhatsAppPromptCard({super.key});

  @override
  ConsumerState<WhatsAppPromptCard> createState() => _WhatsAppPromptCardState();
}

class _WhatsAppPromptCardState extends ConsumerState<WhatsAppPromptCard> {
  bool _busy = false;
  bool _hidden = false;

  Future<void> _enable() async {
    final l = context.l;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await ref.read(retailRepositoryProvider).setWhatsAppOptIn(true);
      ref.invalidate(profileProvider);
      messenger.showSnackBar(SnackBar(content: Text(l(K.whatsappCardDone))));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(localizedFailureMessage(l, failureOf(e)))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _dismiss() async {
    setState(() => _hidden = true);
    await ref.read(localStoreProvider).dismissWhatsappCard();
  }

  @override
  Widget build(BuildContext context) {
    final profile = ref.watch(profileProvider).value;
    if (_hidden ||
        profile == null ||
        profile.whatsappOptIn ||
        !ref.read(retailRepositoryProvider).whatsappAvailable ||
        ref.read(localStoreProvider).whatsappCardDismissed()) {
      return const SizedBox.shrink();
    }
    final l = context.l;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Entrance(
            child: _ActionCard(
              icon: Icons.chat_rounded,
              title: l(K.whatsappCardTitle),
              subtitle: l(K.whatsappCardBody),
              onTap: _busy ? () {} : _enable,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FilledButton(key: const ValueKey('whatsapp-card-enable'), onPressed: _busy ? null : _enable, child: Text(l(K.whatsappCardEnable))),
                  IconButton(tooltip: l(K.whatsappCardClose), onPressed: _dismiss, icon: const Icon(Icons.close_rounded)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NextBookingBanner extends ConsumerWidget {
  const _NextBookingBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final next = ref.watch(nextBookingProvider);
    if (next == null) return const SizedBox.shrink();
    final l = context.l;
    final f = RFmt(l);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Entrance(
            child: _ActionCard(
              icon: Icons.event_available_rounded,
              title: l(K.upcomingBooking),
              subtitle: _nextBookingLines(next, f),
              onTap: () => context.push('/booking/${next.id}'),
            ),
          ),
        ),
      ),
    );
  }
}

/// Shown before the first search: unfinished and upcoming bookings, recently
/// viewed stations, and how booking works.
class _StartSections extends ConsumerWidget {
  const _StartSections();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final now = DateTime.now();
    final recent = ref.watch(recentStationsProvider);
    final favourites = ref.watch(favouriteStationsProvider);
    final waits = ref.watch(myWaitlistProvider).value ?? const <WaitlistEntry>[];
    final next = ref.watch(nextBookingProvider);
    final draft = ref.watch(bookingFlowProvider);
    final pastBookings = recentBookingsByStation(ref.watch(myBookingsProvider).value ?? const [], now);
    final children = <Widget>[
      if (draft != null && draft.start.isAfter(now))
        _ActionCard(
          icon: Icons.pending_actions_rounded,
          title: l(K.continueBookingTitle),
          subtitle: '${draft.stationName} · ${f.slot(draft.start, draft.end)}',
          onTap: () => draft.bookingId != null ? context.push('/book/pay/${draft.bookingId}') : continueBooking(context, ref),
          trailing: TextButton(onPressed: () => ref.read(bookingFlowProvider.notifier).clear(), child: Text(l(K.discard))),
        ),
      if (next != null)
        _ActionCard(
          icon: Icons.event_available_rounded,
          title: l(K.upcomingBooking),
          subtitle: _nextBookingLines(next, f),
          onTap: () => context.push('/booking/${next.id}'),
        ),
      for (final w in waits.where((w) => w.notifiedStart != null && w.notifiedStart!.isAfter(now)))
        _ActionCard(
          icon: Icons.notifications_active_rounded,
          title: l(K.waitlistOpenTitle),
          subtitle: l(K.waitlistOpenBody, {'station': w.stationName, 'when': f.dateTime(w.notifiedStart!)}),
          onTap: () => context.push('/station/${w.stationId}?date=${RFmt.istDate(w.notifiedStart!).toIso8601String().substring(0, 10)}'),
          trailing: FilledButton(
            onPressed: () => context.push('/station/${w.stationId}?date=${RFmt.istDate(w.notifiedStart!).toIso8601String().substring(0, 10)}'),
            child: Text(l(K.bookNow)),
          ),
        ),
      if (waits.any((w) => w.notifiedAt == null)) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
          child: Text(l(K.waitlistTitle), style: t.textTheme.titleMedium),
        ),
        for (final w in waits.where((w) => w.notifiedAt == null))
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              leading: const CircleAvatar(child: Icon(Icons.hourglass_top_rounded)),
              title: Text(w.stationName, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text('${f.slot(w.windowStart, w.windowEnd)} · ${f.duration(Duration(minutes: w.minutes))}', maxLines: 2),
              trailing: IconButton(
                tooltip: l(K.leaveWaitlist),
                icon: const Icon(Icons.close_rounded),
                onPressed: () async {
                  await ref.read(retailRepositoryProvider).leaveWaitlist(w.id).catchError((_) {});
                  ref.invalidate(myWaitlistProvider);
                },
              ),
              onTap: () => context.push('/station/${w.stationId}?date=${RFmt.istDate(w.windowStart).toIso8601String().substring(0, 10)}'),
            ),
          ),
      ],
      if (pastBookings.isNotEmpty) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
          child: Text(l(K.recentBookings), style: t.textTheme.titleMedium),
        ),
        for (final b in pastBookings)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              leading: const CircleAvatar(child: Icon(Icons.replay_rounded)),
              title: Text(b.stationName, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                l(K.recentBookingLine, {'date': f.day(b.startAt), 'time': f.time(b.startAt), 'length': f.duration(b.endAt.difference(b.startAt))}),
                maxLines: 2,
              ),
              trailing: FilledButton.tonal(onPressed: () => context.push(bookAgainPath(b)), child: Text(l(K.bookAgain))),
              onTap: () => context.push('/booking/${b.id}'),
            ),
          ),
      ],
      if (favourites.isNotEmpty) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
          child: Text(l(K.favourites), style: t.textTheme.titleMedium),
        ),
        for (final r in favourites.take(6))
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              leading: const CircleAvatar(child: Icon(Icons.favorite_rounded, color: Colors.redAccent)),
              title: Text(r.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(r.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: FilledButton.tonal(onPressed: () => context.push('/station/${r.id}'), child: Text(l(K.bookAgain))),
              onTap: () => context.push('/station/${r.id}'),
            ),
          ),
      ],
      if (recent.isNotEmpty) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
          child: Row(
            children: [
              Expanded(child: Text(l(K.recentlyViewed), style: t.textTheme.titleMedium)),
              TextButton(onPressed: () => ref.read(recentStationsProvider.notifier).clear(), child: Text(l(K.clear))),
            ],
          ),
        ),
        for (final r in recent.take(5))
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              leading: const CircleAvatar(child: Icon(Icons.history_rounded)),
              title: Text(r.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(r.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => context.push('/station/${r.id}'),
            ),
          ),
      ],
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
        child: Text(l(K.howItWorks), style: t.textTheme.titleMedium),
      ),
      _HowStep(n: 1, icon: Icons.travel_explore_rounded, title: l(K.how1Title), body: l(K.how1Body)),
      _HowStep(n: 2, icon: Icons.event_available_rounded, title: l(K.how2Title), body: l(K.how2Body)),
      _HowStep(n: 3, icon: Icons.verified_user_outlined, title: l(K.how3Title), body: l(K.how3Body)),
      const SizedBox(height: 12),
      _ActionCard(
        icon: Icons.confirmation_number_outlined,
        title: l(K.findMyBooking),
        subtitle: l(K.findMyBookingHint),
        onTap: () => context.push('/find-booking'),
      ),
    ];
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: staggered(children)),
        ),
      ),
    );
  }
}

class _ActionCard extends StatelessWidget {
  const _ActionCard({required this.icon, required this.title, required this.subtitle, required this.onTap, this.trailing});
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Pressable(
      child: Card(
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(gradient: Brand.gradient, borderRadius: BorderRadius.circular(14)),
                  child: Icon(icon, color: Colors.white),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: Theme.of(context).textTheme.titleSmall),
                      const SizedBox(height: 2),
                      Text(subtitle, style: Theme.of(context).textTheme.bodySmall, maxLines: 3, overflow: TextOverflow.ellipsis),
                    ],
                  ),
                ),
                trailing ?? const Icon(Icons.chevron_right_rounded),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class _HowStep extends StatelessWidget {
  const _HowStep({required this.n, required this.icon, required this.title, required this.body});
  final int n;
  final IconData icon;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 18,
            backgroundColor: t.colorScheme.primary.withValues(alpha: 0.12),
            child: Icon(icon, size: 18, color: t.colorScheme.primary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: t.textTheme.titleSmall),
                Text(body, style: t.textTheme.bodySmall?.copyWith(height: 1.4)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Area name for a spot, for the Near Me location pill; null if unknown.
final areaNameProvider = FutureProvider.family<String?, (double, double)>((ref, spot) async {
  try {
    return await ref.watch(retailRepositoryProvider).areaName(spot.$1, spot.$2);
  } catch (_) {
    return null;
  }
});

extension on Scaffold {
  /// Wraps the page so a solid strip covers the status bar.
  Widget withStatusBarShield() => Stack(children: [this, const StatusBarShield()]);
}
