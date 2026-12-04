import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:shared_ui/shared_ui.dart';

import '../../l10n/l10n.dart';

/// Full-screen "Switching to Booking Mode" while Advance is turned on or
/// off: the page behind is blurred, a charger in a spinning ring, a title,
/// a line on what is changing and a bar that fills over [duration].
class ModeSwitchingOverlay extends StatefulWidget {
  const ModeSwitchingOverlay({super.key, required this.advance, required this.duration});

  /// Switching to advance booking (else to walk-in).
  final bool advance;
  final Duration duration;

  @override
  State<ModeSwitchingOverlay> createState() => _ModeSwitchingOverlayState();
}

class _ModeSwitchingOverlayState extends State<ModeSwitchingOverlay> with TickerProviderStateMixin {
  late final AnimationController _spin = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));
  late final AnimationController _fill = AnimationController(vsync: this, duration: widget.duration);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _spin.value = 0.3;
      _fill.value = 0.6;
    } else {
      if (!_spin.isAnimating) _spin.repeat();
      if (!_fill.isAnimating && _fill.value == 0) _fill.forward();
    }
  }

  @override
  void dispose() {
    _spin.dispose();
    _fill.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    final dark = t.brightness == Brightness.dark;
    final ink = dark ? Colors.white : const Color(0xFF111827);
    final muted = dark ? const Color(0xFFD1D5DB) : const Color(0xFF4B5563);
    return PopScope(
      canPop: false,
      child: Material(
        key: const ValueKey('mode-switching'),
        type: MaterialType.transparency,
        child: Stack(fit: StackFit.expand, children: [
          BackdropFilter(
            filter: ui.ImageFilter.blur(sigmaX: 6, sigmaY: 6),
            child: ColoredBox(color: (dark ? Colors.black : const Color(0xFFE5E7EB)).withValues(alpha: dark ? 0.55 : 0.55)),
          ),
          // Soft white glow behind the text, as in the design.
          Center(
            child: Container(
              width: 420,
              height: 520,
              decoration: BoxDecoration(
                gradient: RadialGradient(colors: [
                  (dark ? const Color(0xFF0F172A) : Colors.white).withValues(alpha: 0.95),
                  (dark ? const Color(0xFF0F172A) : Colors.white).withValues(alpha: 0),
                ]),
              ),
            ),
          ),
          Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                SizedBox.square(
                  dimension: 150,
                  child: Stack(alignment: Alignment.center, children: [
                    Container(
                      width: 132,
                      height: 132,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: RadialGradient(colors: [Color(0xFF22C55E), Color(0xFF15803D)]),
                        boxShadow: [BoxShadow(color: Color(0x5522C55E), blurRadius: 30, spreadRadius: 4)],
                      ),
                    ),
                    AnimatedBuilder(
                      animation: _spin,
                      builder: (_, _) => Transform.rotate(
                        angle: _spin.value * 2 * math.pi,
                        child: CustomPaint(size: const Size.square(150), painter: _RingPainter()),
                      ),
                    ),
                    const Icon(Icons.ev_station_rounded, size: 64, color: Colors.white),
                  ]),
                ),
                const SizedBox(height: 26),
                Text(
                  widget.advance ? l(K.switchingToAdvance) : l(K.switchingToWalkIn),
                  textAlign: TextAlign.center,
                  style: t.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800, color: ink, fontSize: 22),
                ),
                const SizedBox(height: 10),
                Text(
                  widget.advance ? l(K.switchingToAdvanceBody) : l(K.switchingToWalkInBody),
                  textAlign: TextAlign.center,
                  style: t.textTheme.bodyLarge?.copyWith(color: muted, height: 1.35),
                ),
                const SizedBox(height: 22),
                SizedBox(
                  width: 240,
                  height: 12,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: dark ? const Color(0xFF374151) : const Color(0xFFE5E7EB),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.white, width: 1.5),
                    ),
                    child: AnimatedBuilder(
                      animation: _fill,
                      builder: (_, _) => FractionallySizedBox(
                        alignment: Alignment.centerLeft,
                        widthFactor: 0.08 + 0.92 * Curves.easeOut.transform(_fill.value),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(8),
                            gradient: const LinearGradient(colors: [Color(0xFF15803D), Brand.green, Color(0xFF4ADE80)]),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Two light arcs on the ring around the charger.
class _RingPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final base = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..color = Colors.white.withValues(alpha: 0.35);
    canvas.drawCircle(rect.center, size.width / 2 - 2, base);
    final arc = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round
      ..shader = const SweepGradient(colors: [Color(0x0086EFAC), Color(0xFF86EFAC), Colors.white]).createShader(rect);
    final r = rect.deflate(2.5);
    canvas.drawArc(r, -math.pi / 2, math.pi * 0.7, false, arc);
    canvas.drawArc(r, math.pi / 2, math.pi * 0.7, false, arc);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
