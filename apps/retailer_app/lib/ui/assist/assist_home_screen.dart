import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import 'package:url_launcher/url_launcher.dart';

import '../../l10n/l10n.dart';
import '../../state/assist.dart';
import '../../state/providers.dart';
import '../../state/search.dart';
import '../common/brand_header.dart';
import '../common/fallback.dart';
import '../common/format.dart';
import '../common/map_tiles.dart';
import '../common/widgets.dart';
import '../profile/help_screen.dart' show supportPhone;
import 'assist_entry.dart';
import 'assist_labels.dart';
import 'assist_widgets.dart';

const assistTileUrl = mapTileUrl;

/// Roadside Assistance tab: the hero, how it works in three steps, Need
/// Assistance Now (needs location on), Call Support, and the customer's
/// previous requests. Guests can look; sending a request needs sign-in.
class AssistHomeScreen extends ConsumerStatefulWidget {
  const AssistHomeScreen({super.key});

  @override
  ConsumerState<AssistHomeScreen> createState() => _AssistHomeScreenState();
}

class _AssistHomeScreenState extends ConsumerState<AssistHomeScreen> {
  bool _checking = false;

  Future<void> _needHelp(AssistanceRequest? open) async {
    if (open != null) {
      context.push('/assist/r/${open.id}');
      return;
    }
    setState(() => _checking = true);
    final ok = await ensureAssistLocation(context, ref);
    if (!mounted) return;
    setState(() => _checking = false);
    if (ok) context.push('/assist/request');
  }

  void _callSupport() {
    if (supportPhone.isEmpty) {
      context.push('/help');
    } else {
      launchUrl(Uri(scheme: 'tel', path: supportPhone));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    final open = ref.watch(openAssistProvider).value;
    final history = ref.watch(assistHistoryProvider);
    final signedIn = ref.watch(customerIdProvider).value != null;
    final green = TextStyle(color: headlineGreen, fontWeight: FontWeight.w800);
    return ExploreLook(
      child: Scaffold(
        body: Stack(children: [
          RefreshIndicator(
            onRefresh: () async {
              ref.invalidate(openAssistProvider);
              ref.invalidate(assistHistoryProvider);
            },
            child: ListView(padding: EdgeInsets.zero, children: [
              BrandHero(
                photo: 'assets/images/assist_hero.png',
                headline: TextSpan(children: [
                  TextSpan(text: l(K.assistHeroRoadside)),
                  TextSpan(text: '\n${l(K.assistHeroAssistance)}', style: green),
                ]),
                subtitle: l(K.assistHeroSubtitle),
                children: [
                  AssistCard(
                    padding: const EdgeInsets.fromLTRB(16, 18, 16, 16),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      const _HowItWorks(),
                      if (open != null) ...[
                        const SizedBox(height: 14),
                        _OpenRequestBanner(open),
                      ],
                      const SizedBox(height: 16),
                      Row(children: [
                        Expanded(
                          flex: 11,
                          child: FilledButton.icon(
                            key: const ValueKey('assist-now'),
                            style: FilledButton.styleFrom(
                              backgroundColor: ExploreColors.green,
                              minimumSize: const Size.fromHeight(52),
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                            ),
                            onPressed: _checking ? null : () => _needHelp(open),
                            icon: _checking
                                ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                                : const Icon(Icons.local_shipping_rounded, size: 20),
                            label: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(open != null ? l(K.assistViewRequest) : l(K.assistNeedNow),
                                  maxLines: 1, style: const TextStyle(fontWeight: FontWeight.w800)),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 8,
                          child: FilledButton.icon(
                            key: const ValueKey('assist-call-support'),
                            style: FilledButton.styleFrom(
                              backgroundColor: ExploreColors.greenSoft,
                              foregroundColor: ExploreColors.greenDark,
                              minimumSize: const Size.fromHeight(52),
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                            ),
                            onPressed: _callSupport,
                            icon: const Icon(Icons.headset_mic_rounded, size: 20),
                            label: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(l(K.assistCallSupport), maxLines: 1, style: const TextStyle(fontWeight: FontWeight.w800)),
                            ),
                          ),
                        ),
                      ]),
                    ]),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 22, 16, 8),
                child: Row(children: [
                  Expanded(
                    child: Text(l(K.assistHistoryTitle),
                        style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800, color: ExploreColors.ink)),
                  ),
                  if ((history.value ?? const []).isNotEmpty)
                    TextButton(
                      key: const ValueKey('assist-view-all'),
                      onPressed: () => context.push('/assist/history'),
                      style: TextButton.styleFrom(foregroundColor: ExploreColors.greenDark),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Text(l(K.assistViewAll), style: const TextStyle(fontWeight: FontWeight.w700)),
                        const Icon(Icons.chevron_right_rounded, size: 18),
                      ]),
                    ),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                child: !signedIn
                    ? _EmptyHistory(text: l(K.assistHistorySignIn))
                    : history.when(
                        skipLoadingOnRefresh: true,
                        loading: () => const SkeletonList(count: 2, itemHeight: 96),
                        error: (e, _) => FailureView(error: e, compact: true, onRetry: () => ref.invalidate(assistHistoryProvider)),
                        data: (list) => list.isEmpty
                            ? _EmptyHistory(text: l(K.assistHistoryEmpty))
                            : Column(children: [
                                for (final (i, r) in list.take(3).indexed)
                                  Padding(padding: const EdgeInsets.only(bottom: 12), child: Entrance(index: i, child: AssistHistoryCard(r))),
                              ]),
                      ),
              ),
            ]),
          ),
          const StatusBarShield(),
        ]),
      ),
    );
  }
}

/// Share Location > Describe Issue > Get Assistance.
class _HowItWorks extends StatelessWidget {
  const _HowItWorks();

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    Widget step(IconData icon, String label, Color fg, Color bg) => Expanded(
          child: Column(children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
              child: Icon(icon, color: fg, size: 22),
            ),
            const SizedBox(height: 6),
            Text(label,
                textAlign: TextAlign.center,
                maxLines: 2,
                style: t.textTheme.labelMedium?.copyWith(color: ExploreColors.ink, fontWeight: FontWeight.w700, height: 1.2)),
          ]),
        );
    const arrow = Padding(
      padding: EdgeInsets.only(bottom: 22),
      child: Icon(Icons.chevron_right_rounded, color: ExploreColors.muted, size: 20),
    );
    return Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
      step(Icons.location_on_rounded, l(K.assistStepShare), ExploreColors.green, ExploreColors.greenSoft),
      arrow,
      step(Icons.edit_note_rounded, l(K.assistStepDescribe), ExploreColors.blue, ExploreColors.blueSoft),
      arrow,
      step(Icons.handyman_rounded, l(K.assistStepGet), ExploreColors.amber, ExploreColors.amberSoft),
    ]);
  }
}

class _OpenRequestBanner extends StatelessWidget {
  const _OpenRequestBanner(this.r);
  final AssistanceRequest r;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    return Material(
      color: ExploreColors.amberSoft,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => context.push('/assist/r/${r.id}'),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(children: [
            Icon(r.status == AssistanceStatus.searching ? Icons.radar_rounded : Icons.car_repair_rounded, color: ExploreColors.amber),
            const SizedBox(width: 10),
            Expanded(
              child: Text(l(K.assistOpenTitle, {'status': l.assistStatus(r.status)}),
                  style: const TextStyle(color: ExploreColors.ink, fontWeight: FontWeight.w700)),
            ),
            const Icon(Icons.chevron_right_rounded, color: ExploreColors.ink),
          ]),
        ),
      ),
    );
  }
}

class _EmptyHistory extends StatelessWidget {
  const _EmptyHistory({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) => AssistCard(
        child: Row(children: [
          const Icon(Icons.history_rounded, color: ExploreColors.muted),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: const TextStyle(color: ExploreColors.muted))),
        ]),
      );
}

/// One previous request: type icon, title, place, date, status and View Details.
class AssistHistoryCard extends StatelessWidget {
  const AssistHistoryCard(this.r, {super.key});
  final AssistanceRequest r;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    final f = RFmt(l);
    final look = breakdownLook(r.breakdownType);
    final status = assistStatusLook(l, r.status);
    final place = r.addressText ?? r.landmark ?? r.garage?.name;
    final muted = t.textTheme.bodySmall?.copyWith(color: ExploreColors.muted);
    return AssistCard(
      padding: const EdgeInsets.all(14),
      child: InkWell(
        onTap: () => context.push('/assist/r/${r.id}'),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(color: look.bg, borderRadius: BorderRadius.circular(14)),
            child: Icon(look.icon, color: look.fg),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                  child: Text(l.breakdown(r.breakdownType),
                      maxLines: 2, style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800, color: ExploreColors.ink)),
                ),
                const SizedBox(width: 8),
                AssistChip(status.label, fg: status.fg, bg: status.bg),
              ]),
              if (place != null) ...[
                const SizedBox(height: 4),
                Row(children: [
                  const Icon(Icons.location_on_outlined, size: 14, color: ExploreColors.muted),
                  const SizedBox(width: 4),
                  Expanded(child: Text(place, maxLines: 1, overflow: TextOverflow.ellipsis, style: muted)),
                ]),
              ],
              const SizedBox(height: 2),
              Row(children: [
                const Icon(Icons.calendar_today_outlined, size: 13, color: ExploreColors.muted),
                const SizedBox(width: 5),
                Expanded(child: Text(f.dateTime(r.createdAt), maxLines: 1, overflow: TextOverflow.ellipsis, style: muted)),
                Text(l(K.assistViewDetails), style: t.textTheme.labelMedium?.copyWith(color: ExploreColors.greenDark, fontWeight: FontWeight.w800)),
                const Icon(Icons.chevron_right_rounded, size: 16, color: ExploreColors.greenDark),
              ]),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// Every previous request (View All).
class AssistHistoryScreen extends StatelessWidget {
  const AssistHistoryScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(context.l(K.assistHistoryTitle))),
        body: const AssistHistoryList(),
      );
}

/// GPS fallback: the customer taps where the vehicle is.
class AssistPickScreen extends ConsumerStatefulWidget {
  const AssistPickScreen({super.key});

  @override
  ConsumerState<AssistPickScreen> createState() => _AssistPickScreenState();
}

class _AssistPickScreenState extends ConsumerState<AssistPickScreen> {
  LatLng? _pin;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final spot = ref.watch(assistSpotProvider);
    final anchor = ref.read(searchAnchorForAssist);
    final center = _pin ??
        (spot != null ? LatLng(spot.latitude, spot.longitude) : (anchor ?? const LatLng(17.385, 78.4867)));
    return Scaffold(
      appBar: AppBar(title: Text(l(K.assistPickTitle))),
      body: Stack(children: [
        FlutterMap(
          options: MapOptions(
            initialCenter: center,
            initialZoom: spot != null || anchor != null ? 15 : 11,
            onTap: (_, p) => setState(() => _pin = p),
            interactionOptions: const InteractionOptions(flags: InteractiveFlag.all & ~InteractiveFlag.rotate),
          ),
          children: [
            TileLayer(urlTemplate: assistTileUrl, userAgentPackageName: 'com.chargekaro.retailer_app'),
            if (_pin != null || spot != null)
              MarkerLayer(markers: [
                Marker(
                  point: _pin ?? LatLng(spot!.latitude, spot.longitude),
                  width: 40,
                  height: 40,
                  alignment: Alignment.topCenter,
                  child: const Icon(Icons.place_rounded, color: Brand.amber, size: 40),
                ),
              ]),
          ],
        ),
        Positioned(
          left: 16,
          right: 16,
          top: 12,
          child: Card(child: Padding(padding: const EdgeInsets.all(12), child: Text(l(K.assistPickHint)))),
        ),
      ]),
      bottomNavigationBar: BottomBar(
        child: FilledButton(
          onPressed: _pin == null
              ? null
              : () {
                  ref.read(assistSpotProvider.notifier).set(AssistSpot(_pin!.latitude, _pin!.longitude, manual: true));
                  context.pop();
                },
          child: Text(l(K.assistUseThisSpot)),
        ),
      ),
    );
  }
}

/// The station search centre, used to open the map picker near the customer.
final searchAnchorForAssist = Provider<LatLng?>((ref) {
  final a = ref.watch(searchProvider).anchor;
  return a == null ? null : LatLng(a.latitude, a.longitude);
});
