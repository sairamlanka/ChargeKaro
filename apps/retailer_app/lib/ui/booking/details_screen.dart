import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:shared_validation/shared_validation.dart';

import '../../data/models.dart';
import '../../l10n/l10n.dart';
import '../../state/booking_flow.dart';
import '../../state/providers.dart';
import '../common/fallback.dart';
import '../common/widgets.dart';
import 'flow_widgets.dart';
import 'phone_verification.dart';
import 'reserve.dart';

/// Step 2: who is charging. Name and mobile are required, email and vehicle
/// are optional. No password: the mobile is verified by a one-time code.
/// When this device already verified the number, Continue reserves the
/// time and opens the payment page straight away.
///
/// A signed-in customer normally skips this screen ([continueBooking]).
/// They only see it when their profile lacks something: [only] then names
/// what to ask for ('name', 'terms') and the rest comes from the profile.
class DetailsScreen extends ConsumerStatefulWidget {
  const DetailsScreen({super.key, this.only});
  final Set<String>? only;

  @override
  ConsumerState<DetailsScreen> createState() => _DetailsScreenState();
}

class _DetailsScreenState extends ConsumerState<DetailsScreen> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _name;
  /// The number verified for this account on this screen or before.
  String? _verifiedPhone;
  late final TextEditingController _phone;
  late final TextEditingController _email;
  late final TextEditingController _vehicle;
  bool _terms = false;
  bool _marketing = false;
  bool _whatsapp = false;
  bool _showTermsError = false;

  @override
  void initState() {
    super.initState();
    final d = ref.read(bookingFlowProvider);
    final repo = ref.read(retailRepositoryProvider);
    final profile = ref.read(profileProvider).value;
    final sessionPhone = repo.sessionPhone;
    _name = TextEditingController(text: d?.fullName.isNotEmpty == true ? d!.fullName : (profile?.fullName ?? ''));
    _phone = TextEditingController(text: sessionPhone ?? d?.phone ?? '');
    if (repo.sessionPhoneVerified) _verifiedPhone = sessionPhone;
    _email = TextEditingController(
        text: (repo.emailSignIn ? repo.sessionEmail : null) ?? (d?.email.isNotEmpty == true ? d!.email : (profile?.contactEmail ?? '')));
    // The WhatsApp line depends on the number typed.
    _phone.addListener(() {
      if (mounted) setState(() {});
    });
    _vehicle = TextEditingController(text: d?.vehicleLabel ?? '');
    _terms = d?.termsAccepted ?? false;
    _marketing = d?.marketingOptIn ?? false;
    _whatsapp = d?.whatsappOptIn ?? false;
  }

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _email.dispose();
    _vehicle.dispose();
    super.dispose();
  }

  Future<void> _useAnotherNumber() async {
    await ref.read(retailRepositoryProvider).signOut().catchError((_) {});
    if (!mounted) return;
    setState(() => _phone.clear());
  }

  bool _busy = false;

  /// Signed in and only asking for what the profile lacks.
  bool get _compact {
    final repo = ref.read(retailRepositoryProvider);
    return widget.only != null && (repo.emailSignIn ? repo.signedIn : repo.sessionPhone != null);
  }
  bool get _askName => !_compact || widget.only!.contains('name');
  bool get _askTerms => !_compact || widget.only!.contains('terms');

  Future<void> _continue() async {
    final valid = _form.currentState!.validate();
    final askTerms = _askTerms;
    setState(() => _showTermsError = askTerms && !_terms);
    if (!valid || (askTerms && !_terms) || _busy) return;
    final phone = normalizeMobile(_phone.text)!;
    final flow = ref.read(bookingFlowProvider.notifier);
    final draft = ref.read(bookingFlowProvider);
    final profile = ref.read(profileProvider).value;
    final compact = _compact;
    final name = _askName ? _name.text.trim() : (profile?.fullName?.trim() ?? draft?.fullName ?? '');
    final email = compact ? (profile?.contactEmail ?? '') : _email.text;
    flow.setContact(fullName: name, phone: phone, email: email, vehicleLabel: compact ? (draft?.vehicleLabel ?? '') : _vehicle.text);
    // Terms not asked means they are already on record.
    flow.setConsents(terms: askTerms ? _terms : true, marketing: askTerms ? _marketing : (draft?.marketingOptIn ?? false));
    final repo = ref.read(retailRepositoryProvider);
    flow.setWhatsAppOptIn(_whatsapp || ref.read(localStoreProvider).knownWhatsAppOptIn(phone));
    // Email sign-in: signed in with this email already skips the code; a new
    // mobile is stored on the login (unconfirmed).
    // Signed in without a verified mobile (an account made by email, also
    // once SMS/WhatsApp is on): same, straight to payment; verifying is
    // optional ("Verify now" here, or after paying). Never a sign-in code,
    // which would sign in to another login.
    final unverifiedAccount = repo.signedIn && !repo.sessionPhoneVerified;
    if ((repo.emailSignIn && repo.signedIn && repo.sessionEmail == email.trim().toLowerCase()) || (!repo.emailSignIn && unverifiedAccount)) {
      setState(() => _busy = true);
      if (phone != repo.sessionPhone && phone != _verifiedPhone) {
        try {
          await repo.setUnverifiedPhone(phone);
        } catch (e) {
          if (mounted) {
            setState(() => _busy = false);
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(localizedFailureMessage(context.l, failureOf(e)))));
          }
          return;
        }
      }
      if (!mounted) return;
      await reconcileProfile(context, ref, enteredName: name, email: email);
      if (!mounted) return;
      await reserveDraft(context, ref, recordConsents: askTerms);
      if (mounted) setState(() => _busy = false);
      return;
    }
    // Already verified on this device with the same number: skip the code.
    if (!repo.emailSignIn && repo.signedIn && repo.sessionPhone == phone) {
      setState(() => _busy = true);
      if (_whatsapp && profile?.whatsappOptIn != true) {
        try {
          await repo.setWhatsAppOptIn(true);
        } catch (_) {
          // Not fatal: it can be turned on in Profile.
        }
      }
      if (!mounted) return;
      await reconcileProfile(context, ref, enteredName: name, email: email);
      if (!mounted) return;
      await reserveDraft(context, ref, recordConsents: askTerms);
      if (mounted) setState(() => _busy = false);
    } else {
      context.push('/book/verify');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    final draft = ref.watch(bookingFlowProvider);
    if (draft == null) return const NoDraftView();
    final repo = ref.watch(retailRepositoryProvider);
    ref.watch(customerIdProvider);
    // Email sign-in: the mobile is not verified, so it stays editable.
    final lockedPhone = repo.emailSignIn || !repo.sessionPhoneVerified ? null : repo.sessionPhone;
    final emailSignIn = repo.emailSignIn;
    final knownWhatsApp = ref.read(localStoreProvider).knownWhatsAppOptIn(normalizeMobile(_phone.text));
    final terms = ref.watch(termsProvider).value;
    final compact = _compact;
    final askName = _askName;
    final askTerms = _askTerms;

    return Scaffold(
      appBar: AppBar(title: Text(l(K.yourDetails))),
      body: Column(children: [
        const StepProgress(step: 1),
        Expanded(
          child: Form(
            key: _form,
            child: AutofillGroup(
              child: PageBody(children: [
                DraftSummaryCard(draft: draft, onChange: () => context.pop()),
                const SizedBox(height: 20),
                if (compact) FlowNotice(text: l(K.completeProfileNotice), icon: Icons.person_outline_rounded),
                if (askName) ...[
                  TextFormField(
                    controller: _name,
                    textCapitalization: TextCapitalization.words,
                    textInputAction: TextInputAction.next,
                    autofillHints: const [AutofillHints.name],
                    maxLength: 80,
                    decoration: InputDecoration(labelText: l(K.fullName), prefixIcon: const Icon(Icons.person_outline_rounded), counterText: ''),
                    validator: (v) {
                      final s = v?.trim() ?? '';
                      if (s.isEmpty) return l(K.nameRequired);
                      if (!isValidName(s)) return l(K.nameInvalid);
                      return null;
                    },
                  ),
                  const SizedBox(height: 12),
                ],
                if (emailSignIn && !compact) ...[
                  EmailField(
                    controller: _email,
                    enabled: !repo.signedIn,
                    helper: repo.signedIn ? l(K.emailSignedInHelper) : null,
                  ),
                  const SizedBox(height: 12),
                ],
                MobileField(
                  controller: _phone,
                  enabled: lockedPhone == null,
                  helper: lockedPhone != null
                      ? l(K.mobileVerifiedHelper)
                      : (emailSignIn || (repo.signedIn && !repo.sessionPhoneVerified) ? l(K.mobileUnverifiedHelper) : null),
                ),
                if (lockedPhone != null)
                  Align(alignment: Alignment.centerLeft, child: TextButton(onPressed: _useAnotherNumber, child: Text(l(K.useAnotherNumber)))),
                // Optional, never blocks paying: verify the number for this account.
                if (lockedPhone == null && repo.signedIn && repo.canVerifyPhone && normalizeMobile(_phone.text) != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: _verifiedPhone == normalizeMobile(_phone.text)
                        ? Padding(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            child: Row(key: const ValueKey('phone-verified'), mainAxisSize: MainAxisSize.min, children: [
                              const Icon(Icons.verified_rounded, color: Brand.green, size: 18),
                              const SizedBox(width: 6),
                              Text(l(K.verifiedLabel), style: TextStyle(color: Brand.greenDeep, fontWeight: FontWeight.w700)),
                            ]),
                          )
                        : TextButton.icon(
                            key: const ValueKey('verify-phone-now'),
                            onPressed: () async {
                              final phone = normalizeMobile(_phone.text)!;
                              if (await showVerifyPhoneSheet(context, phone) && mounted) {
                                ref.invalidate(profileProvider);
                                setState(() => _verifiedPhone = phone);
                              }
                            },
                            icon: const Icon(Icons.sms_outlined, size: 18),
                            label: Text(l(K.verifyNowOptional)),
                          ),
                  ),
                if (repo.whatsappAvailable && ref.watch(profileProvider).value?.whatsappOptIn != true)
                  WhatsAppOptInTile(value: _whatsapp, known: knownWhatsApp, onChanged: (v) => setState(() => _whatsapp = v)),
                // Signed in: email and vehicle come from the profile and the draft.
                if (!compact) ...[
                  const SizedBox(height: 12),
                  if (!emailSignIn)
                  TextFormField(
                    controller: _email,
                    keyboardType: TextInputType.emailAddress,
                    textInputAction: TextInputAction.next,
                    autofillHints: const [AutofillHints.email],
                    decoration: InputDecoration(
                      labelText: l(K.emailOptional),
                      helperText: l(K.emailHelper),
                      helperMaxLines: 2,
                      prefixIcon: const Icon(Icons.alternate_email_rounded),
                    ),
                    validator: (v) => (v == null || v.trim().isEmpty) ? null : (Validators.email(v) == null ? null : l(K.emailInvalid)),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _vehicle,
                    textInputAction: TextInputAction.done,
                    maxLength: 40,
                    decoration: InputDecoration(
                      labelText: l(K.vehicleOptional),
                      hintText: l(K.vehicleHint),
                      prefixIcon: const Icon(Icons.electric_car_outlined),
                      counterText: '',
                    ),
                  ),
                ],
                if (askTerms) ...[
                  const SizedBox(height: 16),
                  CheckboxListTile(
                    value: _terms,
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    onChanged: (v) => setState(() {
                      _terms = v ?? false;
                      if (_terms) _showTermsError = false;
                    }),
                    title: Text(l(K.acceptTerms)),
                    subtitle: _showTermsError
                        ? Text(l(K.acceptTermsRequired), style: TextStyle(color: t.colorScheme.error))
                        : Text(l(K.termsVersion, {'v': terms?.termsVersion ?? '…'}), style: t.textTheme.bodySmall),
                    secondary: IconButton(
                      tooltip: l(K.readTerms),
                      onPressed: () => context.push('/help?section=terms'),
                      icon: const Icon(Icons.open_in_new_rounded),
                    ),
                  ),
                  CheckboxListTile(
                    value: _marketing,
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    onChanged: (v) => setState(() => _marketing = v ?? false),
                    title: Text(l(K.marketingOptIn)),
                    subtitle: Text(l(K.marketingOptInHint), style: t.textTheme.bodySmall),
                  ),
                ],
                const SizedBox(height: 8),
                FlowNotice(text: l(K.privacyShort), icon: Icons.lock_outline_rounded),
              ]),
            ),
          ),
        ),
      ]),
      bottomNavigationBar: BottomBar(
        child: GradientButton(
          label: lockedPhone != null || (repo.signedIn && !repo.sessionPhoneVerified) ? l(K.continueLabel) : l(K.continueVerify),
          icon: Icons.arrow_forward_rounded,
          busy: _busy,
          onPressed: _continue,
        ),
      ),
    );
  }
}

/// After phone verification: if the account already has a different name,
/// ask which one to keep instead of silently overwriting it.
Future<void> reconcileProfile(BuildContext context, WidgetRef ref, {required String enteredName, required String email}) async {
  final repo = ref.read(retailRepositoryProvider);
  final l = context.l;
  CustomerProfile? profile;
  try {
    profile = await repo.profile();
  } catch (_) {
    profile = null;
  }
  String? newName;
  final saved = profile?.fullName?.trim() ?? '';
  if (saved.isEmpty) {
    newName = enteredName;
  } else if (saved.toLowerCase() != enteredName.trim().toLowerCase() && context.mounted) {
    final useNew = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.badge_outlined),
        title: Text(l(K.accountExistsTitle)),
        content: Text(l(K.accountExistsBody, {'saved': saved, 'entered': enteredName})),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(l(K.keepSavedName, {'name': saved}))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(l(K.useNewName, {'name': enteredName}))),
        ],
      ),
    );
    if (useNew == true) newName = enteredName;
  }
  final e = email.trim();
  final wantsEmail = e.isNotEmpty && e.toLowerCase() != (profile?.contactEmail ?? '').toLowerCase();
  try {
    await repo.updateProfile(fullName: newName, receiptEmail: wantsEmail ? e : null);
  } catch (err) {
    // Not fatal: the booking still works and details can be edited later.
    // An email that belongs to another account is said plainly.
    final f = failureOf(err);
    if (f.code == 'email_in_use' && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(localizedFailureMessage(l, f))));
    }
  }
  ref.invalidate(profileProvider);
}
