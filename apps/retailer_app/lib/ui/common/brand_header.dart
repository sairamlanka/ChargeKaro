import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_ui/shared_ui.dart';

import '../../l10n/l10n.dart';
import '../profile/notifications_screen.dart';
import '../profile/verify_email_screen.dart' show ProfileTabIcon;

/// Light colours of the design mockups (Explore, Map, Assistance), used even
/// when the phone is in dark mode: page, cards, text and the brand greens.
abstract final class ExploreColors {
  static const page = Color(0xFFEEF3F8);
  static const card = Colors.white;
  static const ink = Color(0xFF111827);
  static const muted = Color(0xFF6B7280);
  static const green = Color(0xFF16A34A);
  static const greenDark = Color(0xFF15803D);
  static const greenSoft = Color(0xFFDCFCE7);
  static const blueSoft = Color(0xFFDBEAFE);
  static const blue = Color(0xFF1D4ED8);
  static const purpleSoft = Color(0xFFEDE9FE);
  static const purple = Color(0xFF6D28D9);
  static const redSoft = Color(0xFFFEE2E2);
  static const red = Color(0xFFDC2626);
  static const amberSoft = Color(0xFFFEF3C7);
  static const amber = Color(0xFFB45309);
  static const grey = Color(0xFFF3F4F6);
  static const navy = Color(0xFF0B1E3B);
  static const greenGradient = LinearGradient(colors: [green, greenDark]);
}

/// Forces the mockups' light look (also in phone dark mode), keeps labels
/// from being cut off at large font sizes (text scale capped at 1.15) and
/// keeps the status bar icons white over the header photo.
class ExploreLook extends StatelessWidget {
  const ExploreLook({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final base = AppTheme.light();
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: MediaQuery(
        data: mq.copyWith(textScaler: mq.textScaler.clamp(maxScaleFactor: 1.15)),
        child: Theme(
          data: base.copyWith(
            scaffoldBackgroundColor: ExploreColors.page,
            colorScheme: base.colorScheme.copyWith(primary: ExploreColors.green, surface: Colors.white, onSurface: ExploreColors.ink),
            cardTheme: base.cardTheme.copyWith(color: Colors.white, surfaceTintColor: Colors.transparent),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Solid strip behind the status bar, so content scrolling up never shows
/// under the clock and battery icons.
class StatusBarShield extends StatelessWidget {
  const StatusBarShield({super.key});

  @override
  Widget build(BuildContext context) => Positioned(
        left: 0,
        right: 0,
        top: 0,
        height: MediaQuery.paddingOf(context).top,
        child: const ColoredBox(color: ExploreColors.navy),
      );
}

/// The shared header: photo on the right over a navy sky, the ChargeKaro
/// logo (optionally with a tagline), notifications and Find My Booking, an
/// optional headline and subtitle, then [children] (cards, mode bar).
class BrandHero extends StatelessWidget {
  const BrandHero({
    super.key,
    this.photo,
    this.headline,
    this.subtitle,
    this.tagline,
    this.children = const [],
    this.photoHeight = 262,
  });

  /// Asset path of the header photo (subject on the right); null: sky only.
  final String? photo;
  final InlineSpan? headline;
  final String? subtitle;
  final String? tagline;
  final List<Widget> children;

  /// Height of the photo area below the status bar.
  final double photoHeight;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final top = MediaQuery.paddingOf(context).top;
    return Stack(children: [
      Positioned(left: 0, right: 0, top: 0, height: top + photoHeight, child: _HeroPhoto(photo: photo)),
      Padding(
        padding: EdgeInsets.fromLTRB(16, top + 6, 16, 0),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              BrandTopRow(tagline: tagline),
              if (headline != null) ...[
                const SizedBox(height: 10),
                Entrance(
                  child: FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: 0.72,
                    child: Text.rich(
                      headline!,
                      style: t.textTheme.headlineSmall?.copyWith(color: Colors.white, fontWeight: FontWeight.w800, height: 1.15, fontSize: 25),
                    ),
                  ),
                ),
              ],
              if (subtitle != null) ...[
                const SizedBox(height: 8),
                Entrance(
                  index: 1,
                  child: FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: 0.6,
                    child: Text(subtitle!,
                        style: t.textTheme.bodySmall?.copyWith(color: Colors.white.withValues(alpha: 0.9), height: 1.35, fontSize: 13)),
                  ),
                ),
              ],
              SizedBox(height: headline == null ? 12 : 20),
              ...children,
            ]),
          ),
        ),
      ),
    ]);
  }
}

/// Green highlight colour used inside headlines ("EV Chargers", "Near You").
const headlineGreen = Color(0xFF4ADE80);

class _HeroPhoto extends StatelessWidget {
  const _HeroPhoto({this.photo});
  final String? photo;

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: Stack(fit: StackFit.expand, children: [
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [ExploreColors.navy, Color(0xFF1E3A5F), Color(0xFF3B4F7A)],
              ),
            ),
          ),
          if (photo != null)
            Positioned(
              right: 0,
              top: MediaQuery.paddingOf(context).top + 46,
              width: MediaQuery.sizeOf(context).width * 0.6,
              child: ShaderMask(
                // Soft left edge so the headline stays readable...
                shaderCallback: (r) => const LinearGradient(colors: [Colors.transparent, Colors.white], stops: [0, 0.3]).createShader(r),
                blendMode: BlendMode.dstIn,
                child: ShaderMask(
                  // ...and a soft top edge into the sky.
                  shaderCallback: (r) => const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Colors.white],
                    stops: [0, 0.35],
                  ).createShader(r),
                  blendMode: BlendMode.dstIn,
                  child: Image.asset(photo!, fit: BoxFit.fitWidth, errorBuilder: (_, _, _) => const SizedBox.shrink()),
                ),
              ),
            ),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x000B1E3B), Color(0x00EEF3F8), ExploreColors.page],
                stops: [0, 0.74, 1],
              ),
            ),
          ),
        ]),
      );
}

/// ChargeKaro logo and name (optionally with a tagline), notifications and
/// Profile: the first row of every branded header.
class BrandTopRow extends StatelessWidget {
  const BrandTopRow({super.key, this.tagline});
  final String? tagline;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    return Row(children: [
      const ChargeLogo(size: 34),
      const SizedBox(width: 8),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text('ChargeKaro', maxLines: 1, style: t.textTheme.titleLarge?.copyWith(color: Colors.white, fontWeight: FontWeight.w800)),
          if (tagline != null)
            Text(tagline!, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.textTheme.bodySmall?.copyWith(color: Colors.white.withValues(alpha: 0.9))),
        ]),
      ),
      const NotificationBell(color: Colors.white),
      // Profile (was a bottom tab; Find My Booking is on My bookings).
      IconButton(
        key: const ValueKey('header-profile'),
        tooltip: l(K.navProfile),
        onPressed: () => context.push('/profile'),
        icon: const IconTheme(data: IconThemeData(color: Colors.white), child: ProfileTabIcon(selected: false)),
      ),
    ]);
  }
}
