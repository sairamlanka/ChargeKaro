import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:shared_validation/shared_validation.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../booking/details_screen.dart' show reconcileProfile;
import '../booking/phone_verification.dart';
import '../booking/reserve.dart' show isValidName;

enum AuthStep { signIn, createAccount, verify }

/// Full-page Sign in / Create account / Verify, used by the first-launch
/// screen and /sign-in. Both forms use the same one-time code: Create account
/// also sends the name and the WhatsApp choice, which are saved once signed
/// in. With email sign-in (OTP_CHANNELS=email) the code goes to the email and
/// the mobile is saved unconfirmed; otherwise the code goes to the mobile.
class AuthScreen extends ConsumerStatefulWidget {
  const AuthScreen({super.key, required this.onSignedIn, this.onSkip, this.reason, this.initialStep = AuthStep.signIn});

  final Future<void> Function() onSignedIn;

  /// Shows "Skip for now" at the top (first launch only).
  final VoidCallback? onSkip;

  /// A line under the title saying why sign-in is needed (e.g. booking).
  final String? reason;
  final AuthStep initialStep;

  @override
  ConsumerState<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends ConsumerState<AuthScreen> {
  final _signInForm = GlobalKey<FormState>();
  final _createForm = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _email = TextEditingController();
  late AuthStep _step = widget.initialStep;

  /// The step the code was asked from (back from Verify returns there).
  AuthStep _from = AuthStep.signIn;
  bool _whatsapp = false;

  /// Email or mobile the code was sent to.
  String? _target;

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _email.dispose();
    super.dispose();
  }

  bool get _emailMode => ref.read(retailRepositoryProvider).emailSignIn;
  bool get _creating => _from == AuthStep.createAccount;

  void _go(AuthStep step) {
    FocusScope.of(context).unfocus();
    setState(() => _step = step);
  }

  void _sendCode(GlobalKey<FormState> form, AuthStep from) {
    if (!form.currentState!.validate()) return;
    _from = from;
    _target = _emailMode ? _email.text.trim().toLowerCase() : normalizeMobile(_phone.text);
    _go(AuthStep.verify);
  }

  /// After the code: saves what Create account asked for, then hands over.
  Future<void> _verified() async {
    final repo = ref.read(retailRepositoryProvider);
    if (_creating) {
      if (!_emailMode && mounted) {
        await reconcileProfile(context, ref, enteredName: _name.text.trim(), email: _email.text.trim());
      }
      if (_whatsapp) {
        final phone = normalizeMobile(_phone.text);
        if (phone != null) await ref.read(localStoreProvider).rememberWhatsAppOptIn(phone, true);
        try {
          await repo.setWhatsAppOptIn(true);
          ref.invalidate(profileProvider);
        } catch (_) {
          // Not fatal: it can be turned on in Profile.
        }
      }
    }
    await widget.onSignedIn();
  }

  /// Back arrow / Android back: Verify -> its form, Create -> Sign in.
  bool get _canStepBack => _step == AuthStep.verify || (_step == AuthStep.createAccount && widget.initialStep != AuthStep.createAccount);

  void _back() {
    if (_step == AuthStep.verify) {
      _go(_from);
    } else if (_canStepBack) {
      _go(AuthStep.signIn);
    } else if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else {
      widget.onSkip?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final showBack = _canStepBack || (widget.onSkip == null && Navigator.of(context).canPop());
    return PopScope(
      canPop: !_canStepBack && widget.onSkip == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          leading: showBack ? IconButton(key: const ValueKey('auth-back'), icon: const Icon(Icons.arrow_back_rounded), onPressed: _back, tooltip: MaterialLocalizations.of(context).backButtonTooltip) : null,
          actions: [
            if (widget.onSkip != null && _step == AuthStep.signIn)
              TextButton(
                key: const ValueKey('welcome-skip'),
                onPressed: widget.onSkip,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.6),
                  child: Text(l(K.welcomeSkip), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
                ),
              ),
            const SizedBox(width: 8),
          ],
        ),
        body: SafeArea(
          top: false,
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
                child: AnimatedSwitcher(
                  duration: Motion.medium,
                  child: KeyedSubtree(
                    key: ValueKey(_step),
                    child: switch (_step) {
                      AuthStep.signIn => _signIn(context),
                      AuthStep.createAccount => _createAccount(context),
                      AuthStep.verify => _verify(context),
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(BuildContext context, List<String> titles, {String? subtitle}) {
    final t = Theme.of(context);
    final big = t.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800, height: 1.25);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SizedBox(height: 8),
      const Center(child: ChargeLogo(size: 80)),
      const SizedBox(height: 20),
      for (final title in titles) Text(title, textAlign: TextAlign.center, style: big),
      if (subtitle != null) ...[
        const SizedBox(height: 8),
        Text(subtitle, textAlign: TextAlign.center, style: t.textTheme.bodyLarge?.copyWith(color: t.colorScheme.onSurfaceVariant)),
      ],
      const SizedBox(height: 24),
    ]);
  }

  Widget _signIn(BuildContext context) {
    final l = context.l;
    final repo = ref.watch(retailRepositoryProvider);
    return Form(
      key: _signInForm,
      child: Column(key: const ValueKey('auth-sign-in'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _header(context, [l(K.signInTitle), l(K.signIn)], subtitle: widget.reason),
        _AuthMobileField(controller: _phone, onSubmitted: repo.emailSignIn ? null : (_) => _sendCode(_signInForm, AuthStep.signIn)),
        if (repo.emailSignIn) ...[
          const SizedBox(height: 14),
          _AuthEmailField(controller: _email, onSubmitted: (_) => _sendCode(_signInForm, AuthStep.signIn)),
        ],
        const SizedBox(height: 20),
        GradientButton(
          key: const ValueKey('auth-send-code'),
          label: l(K.sendCode),
          icon: repo.emailSignIn ? Icons.mark_email_read_outlined : Icons.sms_outlined,
          onPressed: () => _sendCode(_signInForm, AuthStep.signIn),
        ),
        if (repo.googleSignIn) ...[
          const SizedBox(height: 24),
          const OrDivider(),
          const SizedBox(height: 24),
          GoogleSignInButton(onSignedIn: widget.onSignedIn, label: l(K.loginWithGoogle), filled: true),
        ],
        const SizedBox(height: 20),
        SizedBox(
          height: 56,
          child: OutlinedButton(
            key: const ValueKey('auth-create-account'),
            onPressed: () => _go(AuthStep.createAccount),
            style: OutlinedButton.styleFrom(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppTheme.fieldRadius)),
              side: BorderSide(color: Theme.of(context).colorScheme.primary, width: 1.6),
              textStyle: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            child: Text(l(K.authCreateAccount)),
          ),
        ),
      ]),
    );
  }

  Widget _createAccount(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    final repo = ref.watch(retailRepositoryProvider);
    return Form(
      key: _createForm,
      child: Column(key: const ValueKey('auth-create'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _header(context, [l(K.authCreateAccount)], subtitle: widget.reason ?? l(K.authNewHere)),
        TextFormField(
          key: const ValueKey('auth-name'),
          controller: _name,
          textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.next,
          autofillHints: const [AutofillHints.name],
          decoration: InputDecoration(hintText: l(K.fullName), prefixIcon: const Icon(Icons.person_outline_rounded)),
          validator: (v) => isValidName(v ?? '') ? null : l(K.nameRequired),
        ),
        const SizedBox(height: 14),
        _AuthMobileField(controller: _phone),
        const SizedBox(height: 14),
        _AuthEmailField(controller: _email, required: repo.emailSignIn, onSubmitted: (_) => _sendCode(_createForm, AuthStep.createAccount)),
        const SizedBox(height: 6),
        CheckboxListTile(
          key: const ValueKey('auth-whatsapp'),
          value: _whatsapp,
          onChanged: (v) => setState(() => _whatsapp = v ?? false),
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          title: Row(children: [
            Flexible(child: Text(l(K.whatsappNotifyOptIn), style: t.textTheme.titleSmall)),
            const SizedBox(width: 8),
            Image.asset('assets/images/whatsapp.png', key: const ValueKey('whatsapp-logo'), width: 24, height: 24),
          ]),
        ),
        const SizedBox(height: 10),
        GradientButton(key: const ValueKey('auth-create-submit'), label: l(K.authCreateAccount), onPressed: () => _sendCode(_createForm, AuthStep.createAccount)),
        if (repo.googleSignIn) ...[
          const SizedBox(height: 24),
          const OrDivider(),
          const SizedBox(height: 24),
          GoogleSignInButton(onSignedIn: widget.onSignedIn),
        ],
        const SizedBox(height: 20),
        Wrap(alignment: WrapAlignment.center, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Text(l(K.authHaveAccount), style: t.textTheme.bodyLarge),
          TextButton(
            key: const ValueKey('auth-go-sign-in'),
            onPressed: () => _go(AuthStep.signIn),
            child: Text(l(K.signIn), style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800, color: t.colorScheme.primary)),
          ),
        ]),
      ]),
    );
  }

  Widget _verify(BuildContext context) {
    final l = context.l;
    final target = _target!;
    if (_emailMode) {
      return Column(key: const ValueKey('auth-verify'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _header(context, [l(K.emailVerifyTitle)]),
        EmailOtpPanel(
          key: ValueKey('email-$target'),
          email: target,
          // Required, saved on the account unverified until SMS is on.
          phone: normalizeMobile(_phone.text),
          name: _creating ? _name.text.trim() : null,
          onChangeEmail: () => _go(_from),
          showChangeEmail: false,
          onVerified: _verified,
        ),
      ]);
    }
    final known = ref.read(localStoreProvider).knownWhatsAppOptIn(target);
    return Column(key: const ValueKey('auth-verify'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _header(context, [l(K.verifyMobileTitle)]),
      OtpPanel(
        key: ValueKey('phone-$target'),
        phone: target,
        whatsappOptIn: (_creating && _whatsapp && ref.read(retailRepositoryProvider).whatsappAvailable) || known,
        onChangeNumber: () => _go(_from),
        onVerified: _verified,
      ),
    ]);
  }
}

/// Mobile with a fixed +91 and a divider, as in the design.
class _AuthMobileField extends StatelessWidget {
  const _AuthMobileField({required this.controller, this.onSubmitted});
  final TextEditingController controller;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    return TextFormField(
      key: const ValueKey('auth-mobile'),
      controller: controller,
      keyboardType: TextInputType.phone,
      textInputAction: onSubmitted == null ? TextInputAction.next : TextInputAction.done,
      autofillHints: const [AutofillHints.telephoneNumberNational],
      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9\s]')), LengthLimitingTextInputFormatter(12)],
      onFieldSubmitted: onSubmitted,
      style: t.textTheme.titleMedium,
      decoration: InputDecoration(
        hintText: l(K.mobileNumber),
        prefixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(width: 12),
          const Icon(Icons.phone_iphone_rounded),
          const SizedBox(width: 12),
          Text('+91', style: t.textTheme.titleMedium),
          Container(width: 1.5, height: 24, margin: const EdgeInsets.only(left: 10, right: 4), color: t.colorScheme.primary),
        ]),
      ),
      validator: (v) => (v == null || v.trim().isEmpty) ? l(K.mobileRequired) : (normalizeMobile(v) == null ? l(K.mobileInvalid) : null),
    );
  }
}

class _AuthEmailField extends StatelessWidget {
  const _AuthEmailField({required this.controller, this.onSubmitted, this.required = true});
  final TextEditingController controller;
  final ValueChanged<String>? onSubmitted;
  final bool required;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    return TextFormField(
      key: const ValueKey('signin-email'),
      controller: controller,
      keyboardType: TextInputType.emailAddress,
      textInputAction: TextInputAction.done,
      autofillHints: const [AutofillHints.email],
      onFieldSubmitted: onSubmitted,
      style: Theme.of(context).textTheme.titleMedium,
      decoration: InputDecoration(hintText: l(K.email), prefixIcon: const Icon(Icons.alternate_email_rounded)),
      validator: (v) {
        final s = v?.trim() ?? '';
        if (s.isEmpty) return required ? l(K.emailRequired) : null;
        return Validators.email(s) == null ? null : l(K.emailInvalid);
      },
    );
  }
}
