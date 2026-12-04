import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_models/shared_models.dart';

import '../../data/location_service.dart';
import '../../l10n/l10n.dart';
import '../../state/assist.dart';
import '../../state/providers.dart';
import '../common/brand_header.dart';

/// Icon and colours for a breakdown type (history cards, the Details grid).
({IconData icon, Color fg, Color bg}) breakdownLook(BreakdownType b) => switch (b) {
      BreakdownType.mechanicalIssue => (icon: Icons.car_crash_rounded, fg: ExploreColors.purple, bg: ExploreColors.purpleSoft),
      BreakdownType.batteryIssue => (icon: Icons.battery_alert_rounded, fg: ExploreColors.green, bg: ExploreColors.greenSoft),
      BreakdownType.outOfCharge => (icon: Icons.ev_station_rounded, fg: ExploreColors.blue, bg: ExploreColors.blueSoft),
      BreakdownType.towing => (icon: Icons.local_shipping_rounded, fg: ExploreColors.red, bg: ExploreColors.redSoft),
      BreakdownType.tyrePuncture => (icon: Icons.tire_repair_rounded, fg: ExploreColors.amber, bg: ExploreColors.amberSoft),
      BreakdownType.other => (icon: Icons.more_horiz_rounded, fg: ExploreColors.muted, bg: ExploreColors.grey),
    };

/// Completed (green), cancelled or closed (red), or still open (amber).
({String label, Color fg, Color bg}) assistStatusLook(L l, AssistanceStatus s) {
  if (s == AssistanceStatus.completed) return (label: l(K.assistChipCompleted), fg: ExploreColors.greenDark, bg: ExploreColors.greenSoft);
  if (s.isClosed) return (label: l(K.assistChipCancelled), fg: ExploreColors.red, bg: ExploreColors.redSoft);
  return (label: l(K.assistChipInProgress), fg: ExploreColors.amber, bg: ExploreColors.amberSoft);
}

/// Before a request: location permission and GPS must be on. Sets the
/// assistance spot and returns true when the phone gave a location. When it
/// can't, explains why and offers to turn it on or to set the spot on the
/// map instead (true when a spot was set there).
Future<bool> ensureAssistLocation(BuildContext context, WidgetRef ref) async {
  final svc = ref.read(locationServiceProvider);
  final r = await svc.current();
  if (r is LocationFound) {
    ref.read(assistSpotProvider.notifier).set(AssistSpot(r.latitude, r.longitude, accuracyM: r.accuracyMeters));
    return true;
  }
  if (!context.mounted) return false;
  final problem = (r as LocationFailed).problem;
  final l = context.l;
  final gpsOff = problem == LocationProblem.servicesOff;
  final choice = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      icon: const Icon(Icons.location_off_rounded, color: ExploreColors.red, size: 36),
      title: Text(l(gpsOff ? K.assistGpsOffTitle : K.assistPermissionTitle)),
      content: Text(l(gpsOff ? K.assistGpsOffBody : K.assistPermissionBody)),
      actions: [
        TextButton(key: const ValueKey('assist-loc-map'), onPressed: () => Navigator.pop(ctx, 'map'), child: Text(l(K.assistSetOnMap))),
        FilledButton(
          key: const ValueKey('assist-loc-on'),
          style: FilledButton.styleFrom(backgroundColor: ExploreColors.green),
          onPressed: () => Navigator.pop(ctx, 'on'),
          child: Text(l(gpsOff ? K.assistTurnOnGps : K.assistAllowLocation)),
        ),
      ],
    ),
  );
  if (!context.mounted || choice == null) return false;
  if (choice == 'map') {
    await context.push('/assist/pick');
    return ref.read(assistSpotProvider) != null;
  }
  if (problem == LocationProblem.denied) {
    // Asks the permission again.
    final again = await svc.current();
    if (again is LocationFound) {
      ref.read(assistSpotProvider.notifier).set(AssistSpot(again.latitude, again.longitude, accuracyM: again.accuracyMeters));
      return true;
    }
  } else if (gpsOff) {
    await svc.openLocationSettings();
  } else if (problem == LocationProblem.deniedForever) {
    await svc.openAppSettings();
  }
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l(K.assistLocationThenRetry))));
  }
  return false;
}

/// Dark app bar of the request flow with the Details > Searching > Assigned
/// stepper underneath.
PreferredSizeWidget assistFlowBar(BuildContext context, {required String title, required int step, List<Widget>? actions}) {
  return AppBar(
    backgroundColor: ExploreColors.navy,
    foregroundColor: Colors.white,
    surfaceTintColor: Colors.transparent,
    title: Text(title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
    actions: actions,
    bottom: PreferredSize(preferredSize: const Size.fromHeight(64), child: AssistStepper(step: step)),
  );
}

/// Three steps; [step] is the current one (0-2), 3 when all are done.
class AssistStepper extends StatelessWidget {
  const AssistStepper({super.key, required this.step});
  final int step;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final labels = [l(K.assistStepDetails), l(K.assistStepSearching), l(K.assistStepAssigned)];
    Widget dot(int i) {
      final done = i < step;
      final current = i == step;
      return Container(
        width: 26,
        height: 26,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: done || current ? ExploreColors.green : Colors.transparent,
          border: Border.all(color: done || current ? ExploreColors.green : Colors.white54, width: 2),
        ),
        alignment: Alignment.center,
        child: done
            ? const Icon(Icons.check_rounded, size: 16, color: Colors.white)
            : Text('${i + 1}', style: TextStyle(color: current ? Colors.white : Colors.white70, fontWeight: FontWeight.w800, fontSize: 12)),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      child: Row(children: [
        for (var i = 0; i < 3; i++) ...[
          Column(mainAxisSize: MainAxisSize.min, children: [
            dot(i),
            const SizedBox(height: 4),
            Text(labels[i],
                style: TextStyle(
                  color: i <= step ? Colors.white : Colors.white60,
                  fontSize: 11.5,
                  fontWeight: i == step ? FontWeight.w800 : FontWeight.w600,
                )),
          ]),
          if (i < 2)
            Expanded(
              child: Container(
                height: 2,
                margin: const EdgeInsets.only(bottom: 18, left: 6, right: 6),
                color: i < step ? ExploreColors.green : Colors.white24,
              ),
            ),
        ],
      ]),
    );
  }
}

/// Green radar pulses around a service icon, while garages are notified.
class AssistRadar extends StatefulWidget {
  const AssistRadar({super.key, this.size = 200});
  final double size;

  @override
  State<AssistRadar> createState() => _AssistRadarState();
}

class _AssistRadarState extends State<AssistRadar> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 2400));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _c.value = 0.5;
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox.square(
        dimension: widget.size,
        child: AnimatedBuilder(
          animation: _c,
          builder: (_, child) => CustomPaint(painter: _RadarPainter(_c.value), child: child),
          child: Center(
            child: Container(
              width: widget.size * 0.32,
              height: widget.size * 0.32,
              decoration: BoxDecoration(
                gradient: ExploreColors.greenGradient,
                shape: BoxShape.circle,
                boxShadow: [BoxShadow(color: ExploreColors.green.withValues(alpha: 0.4), blurRadius: 18)],
              ),
              child: Icon(Icons.car_repair_rounded, color: Colors.white, size: widget.size * 0.15),
            ),
          ),
        ),
      );
}

class _RadarPainter extends CustomPainter {
  _RadarPainter(this.t);
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final max = size.width / 2;
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = ExploreColors.green.withValues(alpha: 0.25);
    for (final f in [0.45, 0.7, 0.95]) {
      canvas.drawCircle(c, max * f, ring);
    }
    for (var i = 0; i < 3; i++) {
      final p = (t + i / 3) % 1;
      canvas.drawCircle(c, max * (0.18 + 0.82 * p), Paint()..color = ExploreColors.green.withValues(alpha: 0.22 * (1 - p)));
    }
    // Sweep.
    final sweep = Paint()
      ..shader = SweepGradient(
        startAngle: 0,
        endAngle: math.pi / 2,
        colors: [ExploreColors.green.withValues(alpha: 0), ExploreColors.green.withValues(alpha: 0.3)],
        transform: GradientRotation(t * 2 * math.pi),
      ).createShader(Rect.fromCircle(center: c, radius: max * 0.95));
    canvas.drawCircle(c, max * 0.95, sweep);
  }

  @override
  bool shouldRepaint(_RadarPainter old) => old.t != t;
}

/// White rounded card used across the assistance screens.
class AssistCard extends StatelessWidget {
  const AssistCard({super.key, required this.child, this.padding = const EdgeInsets.all(16), this.color = Colors.white});
  final Widget child;
  final EdgeInsets padding;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        padding: padding,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(20),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.06), blurRadius: 16, offset: const Offset(0, 6))],
        ),
        child: child,
      );
}

/// Small rounded label (status, service).
class AssistChip extends StatelessWidget {
  const AssistChip(this.label, {super.key, required this.fg, required this.bg, this.icon});
  final String label;
  final Color fg;
  final Color bg;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 14, color: fg), const SizedBox(width: 4)],
          Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontWeight: FontWeight.w700, fontSize: 12))),
        ]),
      );
}
