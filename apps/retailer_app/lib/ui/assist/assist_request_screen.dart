import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_validation/shared_validation.dart';

import '../../l10n/l10n.dart';
import '../../state/assist.dart';
import '../../state/providers.dart';
import '../booking/phone_verification.dart';
import '../common/brand_header.dart';
import '../common/fallback.dart';
import '../common/widgets.dart';
import '../explore/explore_screen.dart' show areaNameProvider;
import 'assist_labels.dart';
import 'assist_widgets.dart';

/// Step 1 (Details): what happened, where, an optional note; then the
/// request goes to verified garages nearby. Vehicle details and the phone
/// the garage calls are below, prefilled from the profile.
class AssistRequestScreen extends ConsumerStatefulWidget {
  const AssistRequestScreen({super.key});

  /// The tiles, in the order shown (two per row).
  static const types = [
    BreakdownType.mechanicalIssue,
    BreakdownType.batteryIssue,
    BreakdownType.outOfCharge,
    BreakdownType.towing,
    BreakdownType.tyrePuncture,
    BreakdownType.other,
  ];

  @override
  ConsumerState<AssistRequestScreen> createState() => _AssistRequestScreenState();
}

class _AssistRequestScreenState extends ConsumerState<AssistRequestScreen> {
  final _form = GlobalKey<FormState>();
  final _makeModel = TextEditingController();
  final _number = TextEditingController();
  final _note = TextEditingController();
  final _landmark = TextEditingController();
  final _phone = TextEditingController();
  BreakdownType? _breakdown;
  AssistVehicleType? _vehicle;
  bool _busy = false;
  bool _phoneFilled = false;
  bool _locating = false;

  /// Same id for every retry of this screen's submit, so a dropped
  /// connection never creates two requests.
  final _clientRequestId = '${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32)}';

  @override
  void dispose() {
    for (final c in [_makeModel, _number, _note, _landmark, _phone]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _submit(String? area) async {
    final l = context.l;
    if (_breakdown == null || !_form.currentState!.validate()) return;
    final spot = ref.read(assistSpotProvider);
    if (spot == null) return;
    String? v(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();
    setState(() => _busy = true);
    try {
      final r = await ref.read(assistanceRepositoryProvider).createRequest(
            clientRequestId: _clientRequestId,
            breakdown: _breakdown!,
            latitude: spot.latitude,
            longitude: spot.longitude,
            accuracyM: spot.accuracyM,
            locationSource: spot.source,
            vehicleType: _vehicle,
            vehicleMakeModel: v(_makeModel),
            vehicleNumber: v(_number),
            description: v(_note),
            addressText: area,
            landmark: v(_landmark),
            contactPhone: Validators.normalizePhone(v(_phone)),
          );
      ref.invalidate(openAssistProvider);
      ref.invalidate(assistHistoryProvider);
      if (!mounted) return;
      if (r.existing) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l(K.assistAlreadyOpen))));
      context.pushReplacement('/assist/r/${r.id}');
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(localizedFailureMessage(l, AppFailure.from(e)))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _relocate() async {
    setState(() => _locating = true);
    await ensureAssistLocation(context, ref);
    if (mounted) setState(() => _locating = false);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    final signedIn = ref.watch(customerIdProvider).value != null;
    final profile = ref.watch(profileProvider).value;
    final spot = ref.watch(assistSpotProvider);
    final area = spot == null ? null : ref.watch(areaNameProvider((spot.latitude, spot.longitude))).value;
    if (!_phoneFilled && profile?.phone != null) {
      _phoneFilled = true;
      _phone.text = profile!.phone!;
    }
    final title = t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800, color: ExploreColors.ink);
    InputDecoration box(String hint, {Widget? prefix}) => InputDecoration(
          hintText: hint,
          prefixIcon: prefix,
          filled: true,
          fillColor: Colors.white,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: Color(0xFFE5E7EB))),
          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: Color(0xFFE5E7EB))),
          focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: ExploreColors.green, width: 1.5)),
        );

    if (!signedIn) {
      return ExploreLook(
        child: Scaffold(
          appBar: assistFlowBar(context, title: l(K.assistFormTitle), step: 0),
          body: PageBody(children: [
            const SizedBox(height: 12),
            Text(l(K.assistSignIn), textAlign: TextAlign.center),
            const SizedBox(height: 16),
            PhoneSignIn(onSignedIn: () async {
              ref.invalidate(profileProvider);
              ref.invalidate(openAssistProvider);
            }),
          ]),
        ),
      );
    }
    final place = spot == null
        ? l(K.assistLocationFailed)
        : spot.manual
            ? (area ?? l(K.assistUsingMapPin))
            : (area ?? '${spot.latitude.toStringAsFixed(5)}, ${spot.longitude.toStringAsFixed(5)}');
    return ExploreLook(
      child: Scaffold(
        appBar: assistFlowBar(context, title: l(K.assistFormTitle), step: 0),
        body: Form(
          key: _form,
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 20, 16, 24), children: [
            Text(l(K.assistWhatHappened), style: title),
            const SizedBox(height: 12),
            LayoutBuilder(builder: (context, c) {
              final w = (c.maxWidth - 12) / 2;
              return Wrap(spacing: 12, runSpacing: 12, children: [
                for (final b in AssistRequestScreen.types)
                  SizedBox(width: w, child: _TypeTile(type: b, selected: _breakdown == b, onTap: () => setState(() => _breakdown = b))),
              ]);
            }),
            const SizedBox(height: 22),
            Text(l(K.assistYourLocation), style: title),
            const SizedBox(height: 10),
            Material(
              color: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: const BorderSide(color: Color(0xFFE5E7EB))),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
                child: Row(children: [
                  const Icon(Icons.location_on_rounded, color: ExploreColors.green),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(place,
                          key: const ValueKey('assist-place'),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: t.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700, color: ExploreColors.ink)),
                      if (spot != null && !spot.manual && (spot.accuracyM ?? 0) > 200)
                        Text(l(K.assistApprox, {'m': spot.accuracyM!.round()}), style: t.textTheme.bodySmall?.copyWith(color: ExploreColors.amber)),
                    ]),
                  ),
                  IconButton(
                    tooltip: l(K.assistRetryLocation),
                    onPressed: _locating ? null : _relocate,
                    icon: _locating
                        ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.my_location_rounded, color: ExploreColors.ink),
                  ),
                  IconButton(
                    key: const ValueKey('assist-edit-place'),
                    tooltip: l(K.assistSetOnMap),
                    onPressed: () => context.push('/assist/pick'),
                    icon: const Icon(Icons.edit_location_alt_outlined, color: ExploreColors.ink),
                  ),
                ]),
              ),
            ),
            const SizedBox(height: 10),
            TextFormField(
              controller: _landmark,
              maxLength: 200,
              decoration: box(l(K.assistLandmark), prefix: const Icon(Icons.flag_outlined)).copyWith(counterText: ''),
            ),
            const SizedBox(height: 22),
            Text(l(K.assistAddNote), style: title),
            const SizedBox(height: 10),
            TextFormField(
              key: const ValueKey('assist-note'),
              controller: _note,
              maxLines: 4,
              maxLength: 250,
              decoration: box(l(K.assistNoteHint)),
            ),
            const SizedBox(height: 8),
            TextFormField(
              controller: _phone,
              decoration: box(l(K.assistPhone), prefix: const Icon(Icons.call_outlined)),
              keyboardType: TextInputType.phone,
              validator: (v) => (v ?? '').trim().isEmpty ? l(K.assistErrPhone) : Validators.phone(v),
            ),
            const SizedBox(height: 8),
            Theme(
              data: t.copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text(l(K.assistVehicleOptional), style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700, color: ExploreColors.ink)),
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Wrap(spacing: 8, runSpacing: 8, children: [
                      for (final v in AssistVehicleType.values)
                        ChoiceChip(
                          label: Text(l.vehicle(v)),
                          selected: _vehicle == v,
                          onSelected: (sel) => setState(() => _vehicle = sel ? v : null),
                        ),
                    ]),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(controller: _makeModel, decoration: box(l(K.assistMakeModel)).copyWith(counterText: ''), maxLength: 80),
                  const SizedBox(height: 10),
                  TextFormField(
                    controller: _number,
                    decoration: box(l(K.assistVehicleNumber)).copyWith(counterText: ''),
                    textCapitalization: TextCapitalization.characters,
                    maxLength: 20,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            AssistNote(icon: Icons.privacy_tip_outlined, text: l(K.assistSendNote)),
            const SizedBox(height: 8),
            AssistNote(icon: Icons.payments_outlined, text: l(K.assistPayNote)),
          ]),
        ),
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: FilledButton(
              key: const ValueKey('assist-find'),
              style: FilledButton.styleFrom(
                backgroundColor: ExploreColors.green,
                minimumSize: const Size.fromHeight(54),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
              onPressed: _busy || _breakdown == null || spot == null ? null : () => _submit(area),
              child: _busy
                  ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white))
                  : Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Flexible(child: Text(l(K.assistFindNearby), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16))),
                      const SizedBox(width: 8),
                      const Icon(Icons.arrow_forward_rounded),
                    ]),
            ),
          ),
        ),
      ),
    );
  }
}

class _TypeTile extends StatelessWidget {
  const _TypeTile({required this.type, required this.selected, required this.onTap});
  final BreakdownType type;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final look = breakdownLook(type);
    final label = l(switch (type) {
      BreakdownType.mechanicalIssue => K.assistTileBreakdown,
      BreakdownType.batteryIssue => K.assistTileBattery,
      BreakdownType.outOfCharge => K.assistTileCharging,
      BreakdownType.towing => K.assistTileTowing,
      BreakdownType.tyrePuncture => K.assistTilePuncture,
      BreakdownType.other => K.assistTileOther,
    });
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? const Color(0xFFF0FDF4) : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: selected ? ExploreColors.green : const Color(0xFFE5E7EB), width: selected ? 2 : 1),
        ),
        child: InkWell(
          key: ValueKey('assist-type-${type.wire}'),
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: SizedBox(
            height: 96,
            child: Stack(children: [
              Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(color: look.bg, borderRadius: BorderRadius.circular(12)),
                      child: Icon(look.icon, color: look.fg, size: 22),
                    ),
                    const SizedBox(height: 8),
                    Text(label,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: ExploreColors.ink, fontWeight: FontWeight.w700, fontSize: 13, height: 1.15)),
                  ]),
                ),
              ),
              if (selected)
                const Positioned(
                  top: 8,
                  right: 8,
                  child: CircleAvatar(radius: 10, backgroundColor: ExploreColors.green, child: Icon(Icons.check_rounded, size: 14, color: Colors.white)),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// An icon and a short explanatory sentence.
class AssistNote extends StatelessWidget {
  const AssistNote({super.key, required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(icon, size: 18, color: t.colorScheme.onSurfaceVariant),
      const SizedBox(width: 10),
      Expanded(child: Text(text, style: t.textTheme.bodySmall)),
    ]);
  }
}
