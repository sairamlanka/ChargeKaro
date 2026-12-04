import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:shared_validation/shared_validation.dart';

import '../../data/models.dart';
import '../../l10n/l10n.dart';
import '../../state/booking_flow.dart';
import '../../state/providers.dart';
import '../booking/phone_verification.dart';
import '../common/fallback.dart';
import '../common/widgets.dart';
import '../station/estimate.dart';
import 'verify_email_screen.dart';

class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final t = Theme.of(context);
    final id = ref.watch(customerIdProvider).value;
    final profile = ref.watch(profileProvider);
    final repo = ref.watch(retailRepositoryProvider);

    final general = SectionCard(
      title: l(K.settings),
      child: Column(children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.translate_rounded),
          title: Text(l(K.language)),
          subtitle: Text(l.code == 'te' ? 'తెలుగు' : 'English'),
          onTap: () => _pickLanguage(context, ref),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.electric_car_rounded),
          title: Text(l(K.myVehicle)),
          subtitle: Text(switch (ref.watch(vehicleProvider)) {
            final v? => '${v.batteryKwh.toStringAsFixed(v.batteryKwh == v.batteryKwh.roundToDouble() ? 0 : 1)} kWh · ${v.fromPercent}% → ${v.toPercent}%',
            null => l(K.vehicleNotSet),
          }),
          trailing: const Icon(Icons.edit_outlined),
          onTap: () => editVehicle(context, ref),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.bolt_rounded),
          title: Text(l(K.myConnector)),
          subtitle: Text(ref.watch(myConnectorProvider)?.label ?? l(K.connectorNotSet)),
          trailing: ref.watch(myConnectorProvider) == null
              ? null
              : IconButton(
                  tooltip: l(K.clearFilters),
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => ref.read(myConnectorProvider.notifier).set(null),
                ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          secondary: const Icon(Icons.notifications_active_outlined),
          title: Text(l(K.bookingReminders)),
          subtitle: Text(l(K.bookingRemindersHint)),
          value: ref.watch(remindersEnabledProvider),
          onChanged: (v) => ref.read(remindersEnabledProvider.notifier).set(v),
        ),
        const AppearanceSettings(),
        ListTile(
          key: const ValueKey('profile-food-orders'),
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.lunch_dining_rounded),
          title: Text(l(K.foodOrdersTitle)),
          subtitle: Text(l(K.foodOrdersHint)),
          onTap: () => context.push('/food-orders'),
        ),
        ListTile(
          key: const ValueKey('profile-payments'),
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.receipt_long_rounded),
          title: Text(l(K.phTitle)),
          subtitle: Text(l(K.phHint)),
          onTap: () => context.push('/profile/payments'),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.support_agent_rounded),
          title: Text(l(K.ticketsTitle)),
          subtitle: Text(l(K.ticketRaise)),
          onTap: () => context.push('/support'),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.help_outline_rounded),
          title: Text(l(K.helpCentre)),
          onTap: () => context.push('/help'),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.privacy_tip_outlined),
          title: Text(l(K.privacyTerms)),
          onTap: () => context.push('/help?section=terms'),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.history_rounded),
          title: Text(l(K.clearRecent)),
          onTap: () async {
            await ref.read(recentStationsProvider.notifier).clear();
            if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l(K.recentCleared))));
          },
        ),
      ]),
    );

    return Scaffold(
      appBar: AppBar(title: Text(l(K.profile))),
      body: id == null
          ? PageBody(children: [
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(gradient: Brand.nightGradient, borderRadius: BorderRadius.circular(24)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(l(K.guestTitle), style: t.textTheme.titleLarge?.copyWith(color: Colors.white, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 6),
                  Text(l(K.guestBody), style: t.textTheme.bodyMedium?.copyWith(color: Colors.white70)),
                  const SizedBox(height: 14),
                  FilledButton.icon(
                    onPressed: () => context.push('/sign-in?next=/profile'),
                    icon: const Icon(Icons.login_rounded),
                    label: Text(l(K.signIn)),
                  ),
                ]),
              ),
              const SizedBox(height: 12),
              general,
            ])
          : profile.when(
              skipLoadingOnRefresh: true,
              loading: () => const SlowLoading(),
              error: (e, _) => FailureView(error: e, onRetry: () => ref.invalidate(profileProvider)),
              data: (p) => RefreshIndicator(
                onRefresh: () async => ref.invalidate(profileProvider),
                child: PageBody(children: [
                  Entrance(
                    child: Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(gradient: Brand.nightGradient, borderRadius: BorderRadius.circular(24)),
                      child: Row(children: [
                        CircleAvatar(
                          radius: 28,
                          backgroundColor: Brand.green,
                          child: Text(
                            (p?.fullName?.trim().isNotEmpty == true ? p!.fullName!.trim()[0] : '?').toUpperCase(),
                            style: t.textTheme.titleLarge?.copyWith(color: Colors.white, fontWeight: FontWeight.w800),
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(p?.fullName?.trim().isNotEmpty == true ? p!.fullName! : l(K.addYourName),
                                style: t.textTheme.titleMedium?.copyWith(color: Colors.white, fontWeight: FontWeight.w700)),
                            Text(maskPhone(repo.sessionPhone ?? p?.phone), style: t.textTheme.bodySmall?.copyWith(color: Colors.white70)),
                          ]),
                        ),
                      ]),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Entrance(
                    index: 1,
                    child: SectionCard(
                      title: l(K.account),
                      child: Column(children: [
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.person_outline_rounded),
                          title: Text(l(K.fullName)),
                          subtitle: Text(p?.fullName ?? '—'),
                          trailing: const Icon(Icons.edit_outlined),
                          onTap: () => _editName(context, ref, p),
                        ),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.phone_iphone_rounded),
                          title: Text(l(K.mobileNumber)),
                          subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(maskPhone(repo.sessionPhone ?? p?.phone)),
                            // Email sign-in keeps the mobile without a code.
                            if (repo.emailSignIn && (repo.sessionPhone ?? p?.phone) != null && !repo.sessionPhoneVerified)
                              StatusChip(l(K.phoneNotVerified), tone: StatusTone.neutral, icon: Icons.info_outline_rounded,
                                  key: const ValueKey('phone-unverified')),
                          ]),
                          trailing: const Icon(Icons.edit_outlined),
                          onTap: () => context.push('/profile/phone'),
                        ),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.alternate_email_rounded),
                          title: Text(l(K.receiptEmail)),
                          subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(p?.contactEmail ?? l(K.notSet)),
                            if (p != null) EmailVerificationChip(profile: p, onAdd: () => _editEmail(context, ref, p)),
                          ]),
                          trailing: const Icon(Icons.edit_outlined),
                          onTap: () => _editEmail(context, ref, p),
                        ),
                      ]),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Entrance(
                    index: 2,
                    child: SectionCard(
                      title: l(K.notificationsTitle),
                      child: Column(children: [
                        if (repo.whatsappAvailable) _WhatsAppSwitch(profile: p),
                        _PrefSwitch(profile: p, prefKey: 'reminders', title: l(K.prefReminders), subtitle: l(K.prefRemindersHint)),
                        _PrefSwitch(profile: p, prefKey: 'email_receipts', title: l(K.prefEmailReceipts), subtitle: l(K.prefEmailReceiptsHint)),
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(l(K.prefEssentialNote), style: t.textTheme.bodySmall),
                        ),
                      ]),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Entrance(index: 3, child: general),
                  const SizedBox(height: 12),
                  Entrance(
                    index: 4,
                    child: SectionCard(
                      title: l(K.dangerZone),
                      child: Column(children: [
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.logout_rounded),
                          title: Text(l(K.signOut)),
                          onTap: () async {
                            final ok = await confirm(context, title: l(K.signOutQ), message: l(K.signOutBody), confirmLabel: l(K.signOut));
                            if (!ok) return;
                            await repo.signOut().catchError((_) {});
                            await ref.read(localStoreProvider).clearOnSignOut();
                            ref.read(bookingFlowProvider.notifier).clear();
                            ref.invalidate(myBookingsProvider);
                          },
                        ),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.delete_forever_outlined, color: t.colorScheme.error),
                          title: Text(l(K.deleteAccount), style: TextStyle(color: t.colorScheme.error)),
                          onTap: () => context.push('/profile/delete'),
                        ),
                      ]),
                    ),
                  ),
                ]),
              ),
            ),
    );
  }

  Future<void> _pickLanguage(BuildContext context, WidgetRef ref) async {
    final current = ref.read(localeProvider).languageCode;
    final code = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: RadioGroup<String>(
          groupValue: current,
          onChanged: (v) => Navigator.pop(ctx, v),
          child: Column(mainAxisSize: MainAxisSize.min, children: const [
            RadioListTile(value: 'en', title: Text('English')),
            RadioListTile(value: 'te', title: Text('తెలుగు (Telugu)')),
          ]),
        ),
      ),
    );
    if (code != null) await ref.read(localeProvider.notifier).set(Locale(code));
  }

  Future<void> _editName(BuildContext context, WidgetRef ref, CustomerProfile? p) async {
    final l = context.l;
    final v = await _textDialog(
      context,
      title: l(K.fullName),
      initial: p?.fullName ?? '',
      validator: (s) => (s?.trim().length ?? 0) < 2 ? l(K.nameInvalid) : null,
      capitalization: TextCapitalization.words,
    );
    if (v == null || !context.mounted) return;
    await _save(context, ref, () => ref.read(retailRepositoryProvider).updateProfile(fullName: v));
  }

  Future<void> _editEmail(BuildContext context, WidgetRef ref, CustomerProfile? p) async {
    final l = context.l;
    final v = await _textDialog(
      context,
      title: l(K.receiptEmail),
      initial: p?.contactEmail ?? '',
      keyboard: TextInputType.emailAddress,
      validator: (s) => (s == null || s.trim().isEmpty) ? null : (Validators.email(s) == null ? null : l(K.emailInvalid)),
      helper: l(K.receiptEmailHint),
    );
    if (v == null || !context.mounted) return;
    await _save(
      context,
      ref,
      () => v.trim().isEmpty
          ? ref.read(retailRepositoryProvider).updateProfile(clearReceiptEmail: true)
          : ref.read(retailRepositoryProvider).updateProfile(receiptEmail: v),
    );
    // A new address: ask once to verify it.
    if (v.trim().isNotEmpty && context.mounted) {
      final fresh = await ref.read(profileProvider.future).catchError((_) => null);
      if (fresh != null && context.mounted) await askToVerifyEmail(context, ref, fresh);
    }
  }
}

Future<void> _save(BuildContext context, WidgetRef ref, Future<void> Function() op) async {
  final l = context.l;
  final messenger = ScaffoldMessenger.of(context);
  try {
    await op();
    ref.invalidate(profileProvider);
    messenger.showSnackBar(SnackBar(content: Text(l(K.saved))));
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(localizedFailureMessage(l, failureOf(e)))));
  }
}

Future<String?> _textDialog(
  BuildContext context, {
  required String title,
  required String initial,
  required FormFieldValidator<String> validator,
  TextInputType? keyboard,
  String? helper,
  TextCapitalization capitalization = TextCapitalization.none,
}) async {
  final ctrl = TextEditingController(text: initial);
  final form = GlobalKey<FormState>();
  final l = context.l;
  final r = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Form(
        key: form,
        child: TextFormField(
          controller: ctrl,
          autofocus: true,
          keyboardType: keyboard,
          textCapitalization: capitalization,
          decoration: InputDecoration(helperText: helper, helperMaxLines: 3),
          validator: validator,
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l(K.cancel))),
        FilledButton(onPressed: () => form.currentState!.validate() ? Navigator.pop(ctx, ctrl.text.trim()) : null, child: Text(l(K.save))),
      ],
    ),
  );
  ctrl.dispose();
  return r;
}

/// WhatsApp first (on) or SMS only (off) for sign-in codes and booking updates.
class _WhatsAppSwitch extends ConsumerStatefulWidget {
  const _WhatsAppSwitch({required this.profile});
  final CustomerProfile? profile;

  @override
  ConsumerState<_WhatsAppSwitch> createState() => _WhatsAppSwitchState();
}

class _WhatsAppSwitchState extends ConsumerState<_WhatsAppSwitch> {
  bool? _pending;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    return SwitchListTile(
      key: const ValueKey('whatsapp-switch'),
      contentPadding: EdgeInsets.zero,
      secondary: const Icon(Icons.chat_rounded),
      title: Text(l(K.prefWhatsApp)),
      subtitle: Text(l(K.prefWhatsAppHint)),
      value: _pending ?? widget.profile?.whatsappOptIn ?? false,
      onChanged: widget.profile == null
          ? null
          : (v) async {
              setState(() => _pending = v);
              await _save(context, ref, () => ref.read(retailRepositoryProvider).setWhatsAppOptIn(v));
              if (mounted) setState(() => _pending = null);
            },
    );
  }
}

class _PrefSwitch extends ConsumerStatefulWidget {
  const _PrefSwitch({required this.profile, required this.prefKey, required this.title, required this.subtitle});
  final CustomerProfile? profile;
  final String prefKey;
  final String title;
  final String subtitle;

  @override
  ConsumerState<_PrefSwitch> createState() => _PrefSwitchState();
}

class _PrefSwitchState extends ConsumerState<_PrefSwitch> {
  bool? _pending;

  @override
  Widget build(BuildContext context) {
    final value = _pending ?? widget.profile?.pref(widget.prefKey) ?? true;
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(widget.title),
      subtitle: Text(widget.subtitle),
      value: value,
      onChanged: (v) async {
        setState(() => _pending = v);
        final prefs = {...?widget.profile?.prefs, widget.prefKey: v};
        await _save(context, ref, () => ref.read(retailRepositoryProvider).updateProfile(prefs: prefs));
        if (mounted) setState(() => _pending = null);
      },
    );
  }
}

/// Change the verified mobile number: a code goes to the new number.
class ChangePhoneScreen extends ConsumerStatefulWidget {
  const ChangePhoneScreen({super.key});

  @override
  ConsumerState<ChangePhoneScreen> createState() => _ChangePhoneScreenState();
}

class _ChangePhoneScreenState extends ConsumerState<ChangePhoneScreen> {
  final _form = GlobalKey<FormState>();
  final _phone = TextEditingController();
  String? _target;
  bool _saving = false;

  @override
  void dispose() {
    _phone.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    return Scaffold(
      appBar: AppBar(title: Text(l(K.changeNumber))),
      body: PageBody(children: [
        Text(ref.read(retailRepositoryProvider).emailSignIn ? l(K.changeNumberUnverifiedBody) : l(K.changeNumberBody)),
        const SizedBox(height: 16),
        if (_target == null)
          Form(
            key: _form,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              MobileField(controller: _phone, autofocus: true),
              const SizedBox(height: 16),
              GradientButton(
                label: ref.read(retailRepositoryProvider).emailSignIn ? l(K.save) : l(K.sendCode),
                icon: ref.read(retailRepositoryProvider).emailSignIn ? Icons.save_outlined : Icons.sms_outlined,
                busy: _saving,
                onPressed: () async {
                  if (!_form.currentState!.validate()) return;
                  final repo = ref.read(retailRepositoryProvider);
                  final n = normalizeMobile(_phone.text);
                  if (n == repo.sessionPhone) {
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l(K.sameNumber))));
                    return;
                  }
                  if (!repo.emailSignIn) {
                    setState(() => _target = n);
                    return;
                  }
                  // Email sign-in: no code to the phone yet; the number is saved unverified.
                  final messenger = ScaffoldMessenger.of(context);
                  setState(() => _saving = true);
                  try {
                    await repo.setUnverifiedPhone(n!);
                    ref.invalidate(profileProvider);
                    messenger.showSnackBar(SnackBar(content: Text(l(K.numberChanged))));
                    if (context.mounted) context.pop();
                  } catch (e) {
                    messenger.showSnackBar(SnackBar(content: Text(localizedFailureMessage(l, failureOf(e)))));
                  } finally {
                    if (mounted) setState(() => _saving = false);
                  }
                },
              ),
            ]),
          )
        else
          OtpPanel(
            phone: _target!,
            purpose: OtpPurpose.changePhone,
            onChangeNumber: () => setState(() => _target = null),
            onVerified: () async {
              ref.invalidate(profileProvider);
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l(K.numberChanged))));
              context.pop();
            },
          ),
      ]),
    );
  }
}

/// Explains what deletion removes and keeps, checks blockers, then files
/// the request.
class DeleteAccountScreen extends ConsumerStatefulWidget {
  const DeleteAccountScreen({super.key});

  @override
  ConsumerState<DeleteAccountScreen> createState() => _DeleteAccountScreenState();
}

final _deletionCheckProvider = FutureProvider.autoDispose<DeletionCheck>((ref) => ref.watch(retailRepositoryProvider).deletionCheck());

class _DeleteAccountScreenState extends ConsumerState<DeleteAccountScreen> {
  final _reason = TextEditingController();
  bool _understood = false;
  bool _busy = false;
  bool _done = false;
  Object? _error;

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(retailRepositoryProvider).requestDeletion(_reason.text.trim().isEmpty ? null : _reason.text.trim());
      if (mounted) setState(() => _done = true);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    if (_done) {
      return Scaffold(
        appBar: AppBar(),
        body: FallbackView(
          icon: Icons.mark_email_read_outlined,
          title: l(K.deleteRequestedTitle),
          message: l(K.deleteRequestedBody),
          tone: StatusTone.success,
          actions: [
            FallbackAction(l(K.signOut), () async {
              await ref.read(retailRepositoryProvider).signOut().catchError((_) {});
              await ref.read(localStoreProvider).clearOnSignOut();
              ref.read(bookingFlowProvider.notifier).clear();
              if (context.mounted) context.go('/');
            }, icon: Icons.logout_rounded, primary: true),
          ],
        ),
      );
    }
    final check = ref.watch(_deletionCheckProvider);
    return Scaffold(
      appBar: AppBar(title: Text(l(K.deleteAccount))),
      body: check.when(
        loading: () => const SlowLoading(),
        error: (e, _) => FailureView(error: e, onRetry: () => ref.invalidate(_deletionCheckProvider)),
        data: (c) => PageBody(children: [
          SectionCard(
            title: l(K.deleteWhatHappens),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(l(K.deleteRemoves), style: t.textTheme.bodyMedium?.copyWith(height: 1.5)),
              const SizedBox(height: 8),
              Text(l(K.deleteKeeps), style: t.textTheme.bodySmall?.copyWith(height: 1.5)),
            ]),
          ),
          const SizedBox(height: 12),
          if (c.pendingRequestAt != null)
            FallbackView(compact: true, icon: Icons.hourglass_top_rounded, title: l(K.deleteAlreadyRequested), message: l(K.deleteRequestedBody))
          else if (c.blocked)
            FallbackView(
              compact: true,
              icon: Icons.block_rounded,
              tone: StatusTone.warning,
              title: l(K.deleteBlockedTitle),
              message: [
                if (c.activeBookings > 0) l(K.deleteBlockedActive),
                if (c.pendingRefunds > 0) l(K.deleteBlockedRefunds),
                if (c.hasRole) l(K.deleteBlockedRole),
              ].join('\n'),
              actions: [if (c.activeBookings > 0) FallbackAction(l(K.myBookings), () => context.go('/bookings'), icon: Icons.receipt_long_rounded)],
            )
          else ...[
            TextField(controller: _reason, maxLines: 3, maxLength: 500, decoration: InputDecoration(labelText: l(K.deleteReasonOptional))),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _understood,
              onChanged: (v) => setState(() => _understood = v ?? false),
              title: Text(l(K.deleteUnderstand)),
            ),
            if (_error != null) Text(localizedFailureMessage(l, failureOf(_error!)), style: TextStyle(color: t.colorScheme.error)),
            const SizedBox(height: 12),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: t.colorScheme.error, foregroundColor: t.colorScheme.onError, minimumSize: const Size.fromHeight(52)),
              onPressed: _understood && !_busy ? _submit : null,
              child: _busy ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : Text(l(K.deleteConfirm)),
            ),
          ],
        ]),
      ),
    );
  }
}

/// Theme (phone setting, light, dark) and a bigger-text option for older
/// users. Saved on this device.
class AppearanceSettings extends ConsumerWidget {
  const AppearanceSettings({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final t = Theme.of(context);
    final look = ref.watch(appearanceProvider);
    final ctl = ref.read(appearanceProvider.notifier);
    const scales = AppearanceController.textScales;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.palette_outlined, color: t.colorScheme.onSurfaceVariant),
          const SizedBox(width: 16),
          Text(l(K.themeLabel), style: t.textTheme.bodyLarge),
        ]),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<ThemeMode>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(value: ThemeMode.system, icon: const Icon(Icons.phone_android_rounded, size: 18), label: Text(l(K.themeSystem))),
              ButtonSegment(value: ThemeMode.light, icon: const Icon(Icons.light_mode_rounded, size: 18), label: Text(l(K.themeLight))),
              ButtonSegment(value: ThemeMode.dark, icon: const Icon(Icons.dark_mode_rounded, size: 18), label: Text(l(K.themeDark))),
            ],
            selected: {look.themeMode},
            onSelectionChanged: (v) => ctl.setThemeMode(v.first),
          ),
        ),
        const SizedBox(height: 16),
        Row(children: [
          Icon(Icons.format_size_rounded, color: t.colorScheme.onSurfaceVariant),
          const SizedBox(width: 16),
          Text(l(K.textSize), style: t.textTheme.bodyLarge),
        ]),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<double>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(value: scales[0], label: Text(l(K.textNormal))),
              ButtonSegment(value: scales[1], label: Text(l(K.textLarge))),
              ButtonSegment(value: scales[2], label: Text(l(K.textExtraLarge))),
            ],
            selected: {look.textScale},
            onSelectionChanged: (v) => ctl.setTextScale(v.first),
          ),
        ),
      ]),
    );
  }
}
