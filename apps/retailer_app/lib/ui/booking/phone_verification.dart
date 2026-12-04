import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:shared_validation/shared_validation.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthChangeEvent, AuthState;

import '../../data/models.dart';
import '../../data/retail_repository.dart';
import '../../data/whatsapp_otp.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../common/fallback.dart';
import '../common/format.dart';
import '../profile/verify_email_screen.dart' show CodeBoxes;

/// Normalises an Indian mobile number to +91XXXXXXXXXX, or null.
String? normalizeMobile(String input) => Validators.normalizePhone(input);

/// Mobile-number field with a fixed +91 hint and inline validation.
class MobileField extends StatelessWidget {
  const MobileField({super.key, required this.controller, this.enabled = true, this.autofocus = false, this.onSubmitted, this.helper});
  final TextEditingController controller;
  final bool enabled;
  final bool autofocus;
  final ValueChanged<String>? onSubmitted;
  final String? helper;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    return TextFormField(
      controller: controller,
      enabled: enabled,
      autofocus: autofocus,
      keyboardType: TextInputType.phone,
      textInputAction: TextInputAction.next,
      autofillHints: const [AutofillHints.telephoneNumber],
      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9+\s-]')), LengthLimitingTextInputFormatter(16)],
      onFieldSubmitted: onSubmitted,
      decoration: InputDecoration(
        labelText: l(K.mobileNumber),
        hintText: '98765 43210',
        prefixText: controller.text.trim().startsWith('+') ? null : '+91 ',
        prefixIcon: const Icon(Icons.phone_iphone_rounded),
        helperText: helper ?? l(K.mobileHelper),
        helperMaxLines: 2,
      ),
      validator: (v) => (v == null || v.trim().isEmpty) ? l(K.mobileRequired) : (normalizeMobile(v) == null ? l(K.mobileInvalid) : null),
    );
  }
}

enum OtpPurpose { signIn, changePhone }

/// "Send OTP and booking updates on WhatsApp", unticked by default. Ticked:
/// WhatsApp first, SMS second; otherwise SMS only.
class WhatsAppOptInTile extends StatelessWidget {
  const WhatsAppOptInTile({super.key, required this.value, required this.onChanged, this.known = false});
  final bool value;
  final ValueChanged<bool> onChanged;

  /// This number already opted in (remembered on this device): no question,
  /// just a line saying where the code goes.
  final bool known;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    if (known) {
      return Padding(
        key: const ValueKey('whatsapp-known'),
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(children: [
          const Icon(Icons.chat_rounded, size: 20, color: Colors.green),
          const SizedBox(width: 10),
          Expanded(child: Text(l(K.whatsappWillUse), style: Theme.of(context).textTheme.bodyMedium)),
        ]),
      );
    }
    return CheckboxListTile(
      key: const ValueKey('whatsapp-opt-in'),
      value: value,
      contentPadding: EdgeInsets.zero,
      controlAffinity: ListTileControlAffinity.leading,
      onChanged: (v) => onChanged(v ?? false),
      secondary: const Icon(Icons.chat_rounded),
      title: Text(l(K.whatsappOptIn)),
      subtitle: Text(l(K.whatsappOptInHint), style: Theme.of(context).textTheme.bodySmall),
    );
  }
}

/// Sends a one-time code and verifies it. With OTP_PROVIDER=whatsapp the
/// code goes by WhatsApp and, after 20 s, "Send by SMS instead" sends the
/// same code by SMS. Paces resends on the device (30 s apart, 60 s for
/// WhatsApp codes; 5 per hour); the server enforces its own limits.
class OtpPanel extends ConsumerStatefulWidget {
  const OtpPanel(
      {super.key, required this.phone, required this.onVerified, this.onChangeNumber, this.purpose = OtpPurpose.signIn, this.whatsappOptIn = false});
  final String phone;

  /// The customer ticked the WhatsApp box: the code goes by WhatsApp first,
  /// and the choice is saved to the profile once signed in.
  final bool whatsappOptIn;
  final Future<void> Function() onVerified;
  final VoidCallback? onChangeNumber;
  final OtpPurpose purpose;

  @override
  ConsumerState<OtpPanel> createState() => _OtpPanelState();
}

class _OtpPanelState extends ConsumerState<OtpPanel> {
  static const maxPerHour = 5;

  Duration get resendAfter => ref.read(retailRepositoryProvider).whatsappOtp ? const Duration(seconds: 60) : const Duration(seconds: 30);

  final _code = TextEditingController();
  final _focus = FocusNode();
  Timer? _tick;
  DateTime? _lastSent;
  bool _sending = false;
  bool _verifying = false;
  AppFailure? _error;
  bool _unavailable = false;

  /// How the last code went out (null: not known, e.g. reopened screen).
  OtpChannel? _channel;

  /// Shows "Send by SMS instead" once the server's wait is over (WhatsApp codes only).
  Timer? _smsOfferTimer;
  bool _smsOffer = false;
  bool _smsSent = false;
  bool _sendingSms = false;

  /// Development builds only: the code the local dev SMS hook received, so
  /// sign-in works without an SMS provider. Never set in production.
  String? _devCode;

  Future<void> _loadDevCode() async {
    if (ref.read(appConfigProvider).environment != 'development') return;
    final repo = ref.read(retailRepositoryProvider);
    for (var i = 0; i < 3 && mounted; i++) {
      String? code;
      try {
        code = await repo.devOtpCode(widget.phone);
      } catch (_) {
        code = null;
      }
      if (code != null && code.isNotEmpty) {
        if (mounted) setState(() => _devCode = code);
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 600));
    }
  }

  @override
  void initState() {
    super.initState();
    final recent = ref.read(localStoreProvider).otpRequests(widget.phone);
    if (recent.isNotEmpty && DateTime.now().difference(recent.last) < const Duration(minutes: 5)) {
      // A code was sent moments ago (e.g. the app was reopened): reuse it.
      _lastSent = recent.last;
      WidgetsBinding.instance.addPostFrameCallback((_) => _loadDevCode());
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => _send());
    }
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_lastSent != null && DateTime.now().difference(_lastSent!) <= resendAfter + const Duration(seconds: 1)) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _smsOfferTimer?.cancel();
    _code.dispose();
    _focus.dispose();
    super.dispose();
  }

  int get _sentLastHour =>
      ref.read(localStoreProvider).otpRequests(widget.phone).where((t) => DateTime.now().difference(t) < const Duration(hours: 1)).length;

  Duration get _waitLeft {
    if (_lastSent == null) return Duration.zero;
    final left = resendAfter - DateTime.now().difference(_lastSent!);
    return left.isNegative ? Duration.zero : left;
  }

  Future<void> _send() async {
    if (_sending || _waitLeft > Duration.zero) return;
    if (_sentLastHour >= maxPerHour) {
      setState(() => _error = const AppFailure(FailureKind.conflict, 'over_sms_send_rate_limit', 'Too many codes requested.'));
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    final repo = ref.read(retailRepositoryProvider);
    try {
      var sent = OtpSent.sms;
      if (widget.purpose == OtpPurpose.signIn) {
        sent = await repo.sendOtp(widget.phone, whatsappOptIn: widget.whatsappOptIn);
      } else {
        await repo.changePhone(widget.phone);
      }
      final now = DateTime.now();
      await ref.read(localStoreProvider).recordOtpRequest(widget.phone, now);
      if (!mounted) return;
      setState(() {
        _lastSent = now;
        _devCode = null;
        _channel = sent.channel;
        _smsSent = sent.channel == OtpChannel.sms;
        _smsOffer = false;
      });
      _smsOfferTimer?.cancel();
      final after = sent.smsFallbackAfter;
      if (after != null) _smsOfferTimer = Timer(after, () => mounted ? setState(() => _smsOffer = true) : null);
      _focus.requestFocus();
      unawaited(_loadDevCode());
    } catch (e) {
      final f = failureOf(e);
      if (!mounted) return;
      setState(() {
        _error = f;
        _unavailable = {'phone_provider_disabled', 'sms_provider_disabled', 'signup_disabled'}.contains(f.code);
      });
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  /// "Send by SMS instead": the same code, once.
  Future<void> _sendBySms() async {
    if (_sendingSms || _smsSent) return;
    setState(() {
      _sendingSms = true;
      _error = null;
    });
    try {
      await ref.read(retailRepositoryProvider).resendOtpBySms(widget.phone);
      if (!mounted) return;
      setState(() {
        _smsSent = true;
        _channel = OtpChannel.sms;
      });
      _focus.requestFocus();
    } catch (e) {
      final f = failureOf(e);
      if (!mounted) return;
      setState(() {
        _error = f;
        if (f.code == 'sms_already_sent') _smsSent = true;
      });
    } finally {
      if (mounted) setState(() => _sendingSms = false);
    }
  }

  bool get _smsOfferVisible =>
      _channel == OtpChannel.whatsapp && !_smsSent && _smsOffer && ref.read(retailRepositoryProvider).otpChannels.sms;

  String _sentText(L l) {
    final phone = maskPhone(widget.phone);
    if (!ref.read(retailRepositoryProvider).whatsappOtp) return l(K.otpSentTo, {'phone': phone});
    return switch (_channel) {
      OtpChannel.whatsapp => l(K.otpSentWhatsApp, {'phone': phone}),
      OtpChannel.sms => l(K.otpSentSms, {'phone': phone}),
      null => l(K.otpSentTo, {'phone': phone}),
    };
  }

  Future<void> _verify() async {
    final code = _code.text.trim();
    if (code.length != 6 || _verifying) return;
    setState(() {
      _verifying = true;
      _error = null;
    });
    final repo = ref.read(retailRepositoryProvider);
    try {
      if (widget.purpose == OtpPurpose.signIn) {
        await repo.verifyOtp(widget.phone, code);
        if (widget.whatsappOptIn) {
          await ref.read(localStoreProvider).rememberWhatsAppOptIn(widget.phone, true);
          try {
            await repo.setWhatsAppOptIn(true);
            ref.invalidate(profileProvider);
          } catch (_) {
            // Not fatal: it can be turned on in Profile.
          }
        }
      } else {
        await repo.confirmPhoneChange(widget.phone, code);
      }
      await widget.onVerified();
    } catch (e) {
      if (!mounted) return;
      var f = failureOf(e);
      // Supabase reports a wrong code as expired; say both.
      if (f.code == 'invalid_credentials' || f.code == 'auth_error') f = AppFailure(f.kind, 'otp_expired', f.message);
      setState(() => _error = f);
      _code.clear();
      _focus.requestFocus();
    } finally {
      if (mounted) setState(() => _verifying = false);
    }
  }

  @override
  Widget build(BuildContext context) => SecureScreen(child: _content(context));

  Widget _content(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    if (_unavailable) {
      return FallbackView(
        compact: true,
        icon: Icons.sms_failed_outlined,
        title: l(K.otpUnavailableTitle),
        message: l(K.otpUnavailable),
        tone: StatusTone.warning,
        actions: [
          FallbackAction(l(K.tryAgain), () {
            setState(() => _unavailable = false);
            _send();
          }, icon: Icons.refresh_rounded),
        ],
      );
    }
    final wait = _waitLeft;
    return AutofillGroup(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(
          _lastSent == null && _sending ? l(K.otpSending) : _sentText(l),
          style: t.textTheme.bodyMedium,
        ),
        if (widget.onChangeNumber != null)
          Align(alignment: Alignment.centerLeft, child: TextButton(onPressed: widget.onChangeNumber, child: Text(l(K.changeNumber)))),
        if (_devCode != null) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: StatusTone.warning.colors(t.colorScheme).$1,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(children: [
              Icon(Icons.developer_mode_rounded, color: StatusTone.warning.colors(t.colorScheme).$2),
              const SizedBox(width: 10),
              Expanded(
                child: Text(l(K.devOtpBanner, {'code': _devCode}),
                    style: TextStyle(color: StatusTone.warning.colors(t.colorScheme).$2, fontWeight: FontWeight.w600)),
              ),
              TextButton(
                onPressed: _verifying
                    ? null
                    : () {
                        _code.text = _devCode!;
                        setState(() {});
                        _verify();
                      },
                child: Text(l(K.devOtpUse)),
              ),
            ]),
          ),
        ],
        const SizedBox(height: 8),
        TextField(
          controller: _code,
          focusNode: _focus,
          autofocus: true,
          enabled: !_verifying,
          keyboardType: TextInputType.number,
          autofillHints: const [AutofillHints.oneTimeCode],
          textAlign: TextAlign.center,
          maxLength: 6,
          style: t.textTheme.headlineSmall?.copyWith(letterSpacing: 12, fontWeight: FontWeight.w700),
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(labelText: l(K.otpCode), counterText: '', hintText: '••••••'),
          onChanged: (v) {
            setState(() {});
            if (v.length == 6) _verify();
          },
          onSubmitted: (_) => _verify(),
        ),
        AnimatedSwitcher(
          duration: Motion.fast,
          child: _error == null
              ? const SizedBox(height: 8)
              : Padding(
                  key: ValueKey(_error!.code),
                  padding: const EdgeInsets.only(top: 8),
                  child: Row(children: [
                    Icon(Icons.error_outline_rounded, color: t.colorScheme.error, size: 18),
                    const SizedBox(width: 6),
                    Expanded(child: Text(localizedFailureMessage(l, _error!), style: TextStyle(color: t.colorScheme.error))),
                  ]),
                ),
        ),
        if (_smsOfferVisible || _sendingSms)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('otp-send-by-sms'),
              onPressed: _sendingSms ? null : _sendBySms,
              icon: const Icon(Icons.sms_outlined, size: 18),
              label: Text(_sendingSms ? l(K.otpSmsSending) : l(K.otpSendBySms)),
            ),
          ),
        const SizedBox(height: 12),
        GradientButton(label: l(K.verify), busy: _verifying, onPressed: _code.text.length == 6 ? _verify : null),
        const SizedBox(height: 8),
        Center(
          child: _sending
              ? Padding(padding: const EdgeInsets.all(12), child: Text(l(K.otpSending)))
              : TextButton(
                  onPressed: wait > Duration.zero ? null : _send,
                  child: Text(wait > Duration.zero ? l(K.otpResendIn, {'t': RFmt(l).countdown(wait)}) : (_lastSent == null ? l(K.otpSend) : l(K.otpResend))),
                ),
        ),
        Text(l(K.otpHelp), textAlign: TextAlign.center, style: t.textTheme.bodySmall),
      ]),
    );
  }
}

/// Enter a mobile number, then the code. Used for signing in from
/// Find My Booking, My Bookings and Profile.
class PhoneSignIn extends ConsumerStatefulWidget {
  const PhoneSignIn({super.key, required this.onSignedIn, this.intro});
  final Future<void> Function() onSignedIn;
  final String? intro;

  @override
  ConsumerState<PhoneSignIn> createState() => _PhoneSignInState();
}

class _PhoneSignInState extends ConsumerState<PhoneSignIn> {
  final _form = GlobalKey<FormState>();
  final _phone = TextEditingController();
  final _email = TextEditingController();
  String? _verifying;
  bool _whatsapp = false;

  @override
  void initState() {
    super.initState();
    // The WhatsApp line depends on the number typed.
    _phone.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _phone.dispose();
    _email.dispose();
    super.dispose();
  }

  bool get _emailSignIn => ref.read(retailRepositoryProvider).emailSignIn;

  /// "Continue with Google" and an OR line above the phone / email form.
  List<Widget> _google(RetailRepository repo) => repo.googleSignIn
      ? [GoogleSignInButton(onSignedIn: widget.onSignedIn), const SizedBox(height: 16), const OrDivider(), const SizedBox(height: 16)]
      : const [];

  void _next() {
    if (!_form.currentState!.validate()) return;
    setState(() => _verifying = _emailSignIn ? _email.text.trim().toLowerCase() : normalizeMobile(_phone.text));
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final repo = ref.watch(retailRepositoryProvider);
    if (repo.emailSignIn) {
      return AnimatedSwitcher(
        duration: Motion.medium,
        child: _verifying != null
            ? EmailOtpPanel(
                key: ValueKey(_verifying),
                email: _verifying!,
                // Required, saved on the account unverified until SMS is on.
                phone: normalizeMobile(_phone.text),
                onChangeEmail: () => setState(() => _verifying = null),
                onVerified: widget.onSignedIn,
              )
            : Form(
                key: _form,
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if (widget.intro != null) Padding(padding: const EdgeInsets.only(bottom: 12), child: Text(widget.intro!)),
                  ..._google(repo),
                  MobileField(controller: _phone, autofocus: !repo.googleSignIn, helper: l(K.mobileSignInHelper)),
                  const SizedBox(height: 12),
                  EmailField(controller: _email, onSubmitted: (_) => _next()),
                  const SizedBox(height: 16),
                  GradientButton(label: l(K.sendCode), icon: Icons.mark_email_read_outlined, onPressed: _next),
                ]),
              ),
      );
    }
    final known = ref.read(localStoreProvider).knownWhatsAppOptIn(normalizeMobile(_phone.text));
    return AnimatedSwitcher(
      duration: Motion.medium,
      child: _verifying != null
          ? OtpPanel(
              key: ValueKey(_verifying),
              phone: _verifying!,
              whatsappOptIn: _whatsapp || known,
              onChangeNumber: () => setState(() => _verifying = null),
              onVerified: widget.onSignedIn,
            )
          : Form(
              key: _form,
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (widget.intro != null) Padding(padding: const EdgeInsets.only(bottom: 12), child: Text(widget.intro!)),
                ..._google(repo),
                MobileField(controller: _phone, autofocus: !repo.googleSignIn, onSubmitted: (_) => _next()),
                const SizedBox(height: 8),
                if (repo.whatsappAvailable)
                  WhatsAppOptInTile(value: _whatsapp, known: known, onChanged: (v) => setState(() => _whatsapp = v)),
                const SizedBox(height: 8),
                GradientButton(label: l(K.sendCode), icon: Icons.sms_outlined, onPressed: _next),
              ]),
            ),
    );
  }
}

/// Email field for sign-in by email code.
class EmailField extends StatelessWidget {
  const EmailField({super.key, required this.controller, this.autofocus = false, this.onSubmitted, this.enabled = true, this.helper});
  final TextEditingController controller;
  final bool autofocus;
  final bool enabled;
  final ValueChanged<String>? onSubmitted;
  final String? helper;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    return TextFormField(
      key: const ValueKey('signin-email'),
      controller: controller,
      enabled: enabled,
      autofocus: autofocus,
      keyboardType: TextInputType.emailAddress,
      textInputAction: TextInputAction.next,
      autofillHints: const [AutofillHints.email],
      onFieldSubmitted: onSubmitted,
      decoration: InputDecoration(
        labelText: l(K.email),
        prefixIcon: const Icon(Icons.alternate_email_rounded),
        helperText: helper ?? l(K.emailSignInHelper),
        helperMaxLines: 2,
      ),
      validator: (v) => (v == null || v.trim().isEmpty) ? l(K.emailRequired) : (Validators.email(v) == null ? null : l(K.emailInvalid)),
    );
  }
}

/// Sign-in by email code (OTP_CHANNELS=email): sends the code on open, six
/// boxes, then signs in. The mobile (and name) go with it; the mobile is
/// stored unconfirmed.
class EmailOtpPanel extends ConsumerStatefulWidget {
  const EmailOtpPanel(
      {super.key, required this.email, required this.onVerified, this.onChangeEmail, this.phone, this.name, this.showChangeEmail = true});

  /// The "Change email" link under the address (the full-page screens use
  /// their back arrow instead). [onChangeEmail] still backs "Use a different
  /// email" when the address can't be used.
  final bool showChangeEmail;
  final String email;
  final String? phone;
  final String? name;
  final Future<void> Function() onVerified;
  final VoidCallback? onChangeEmail;

  @override
  ConsumerState<EmailOtpPanel> createState() => _EmailOtpPanelState();
}

class _EmailOtpPanelState extends ConsumerState<EmailOtpPanel> {
  static const _resendAfter = Duration(seconds: 60);
  final _code = TextEditingController();
  final _focus = FocusNode();
  Timer? _tick;
  DateTime? _sentAt;
  bool _sending = false;
  bool _checking = false;
  AppFailure? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _send());
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _sentAt != null && _waitLeft > Duration.zero) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _code.dispose();
    _focus.dispose();
    super.dispose();
  }

  Duration get _waitLeft {
    if (_sentAt == null) return Duration.zero;
    final left = _resendAfter - DateTime.now().difference(_sentAt!);
    return left.isNegative ? Duration.zero : left;
  }

  Future<void> _send() async {
    if (_sending || !mounted) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await ref.read(retailRepositoryProvider).sendEmailSignInCode(widget.email);
      if (!mounted) return;
      setState(() => _sentAt = DateTime.now());
      _focus.requestFocus();
    } catch (e) {
      if (mounted) setState(() => _error = failureOf(e));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _verify() async {
    final code = _code.text.trim();
    if (code.length != 6 || _checking) return;
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      final status = await ref.read(retailRepositoryProvider)
          .verifyEmailSignInCode(widget.email, code, phone: widget.phone, name: widget.name);
      ref.invalidate(profileProvider);
      if (status == 'in_use' && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.l(K.errPhoneInUse))));
      }
      await widget.onVerified();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = failureOf(e));
      _code.clear();
      _focus.requestFocus();
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) => SecureScreen(child: _content(context));

  Widget _content(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    final wait = _waitLeft;
    String mmss(Duration d) => '${d.inMinutes.toString().padLeft(2, '0')}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
    return Column(key: const ValueKey('email-otp-panel'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(_sentAt == null && _sending ? l(K.otpSending) : l(K.codeSentToLine),
          textAlign: TextAlign.center, style: t.textTheme.bodyLarge?.copyWith(color: t.colorScheme.onSurfaceVariant)),
      const SizedBox(height: 8),
      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        const Icon(Icons.mail_outline_rounded, size: 22),
        const SizedBox(width: 8),
        Flexible(child: Text(widget.email, overflow: TextOverflow.ellipsis, style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600))),
      ]),
      if (widget.onChangeEmail != null && widget.showChangeEmail)
        Center(child: TextButton(onPressed: widget.onChangeEmail, child: Text(l(K.changeEmail)))),
      const SizedBox(height: 20),
      CodeBoxes(controller: _code, focusNode: _focus, enabled: !_checking, onChanged: (_) {
        setState(() {});
        if (_code.text.length == 6) _verify();
      }),
      if (_error != null)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(localizedFailureMessage(l, _error!), textAlign: TextAlign.center, style: TextStyle(color: t.colorScheme.error)),
        ),
      const SizedBox(height: 16),
      // An admin / business login's email: a new code won't help.
      if (_error?.code == 'not_customer_account' && widget.onChangeEmail != null)
        Center(
          child: TextButton(
            key: const ValueKey('use-other-email'),
            onPressed: widget.onChangeEmail,
            child: Text(l(K.useDifferentEmail), style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
        )
      else
        Center(
        child: wait > Duration.zero
            ? Padding(
                key: const ValueKey('resend-wait'),
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text.rich(TextSpan(style: t.textTheme.bodyLarge, children: [
                  TextSpan(text: '${l(K.resendCodeInPrefix)} '),
                  TextSpan(text: mmss(wait), style: TextStyle(fontWeight: FontWeight.w800, color: t.colorScheme.primary)),
                ])),
              )
            : TextButton(
                onPressed: _sending ? null : _send,
                child: Text(l(K.emailCodeResend), style: const TextStyle(fontWeight: FontWeight.w700)),
              ),
      ),
      const SizedBox(height: 12),
      GradientButton(label: l(K.verify), busy: _checking, onPressed: _code.text.length == 6 ? _verify : null),
      const SizedBox(height: 12),
      Text(l(K.codeSpamHint), textAlign: TextAlign.center, style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
    ]);
  }
}


/// Verifies [phone] for the signed-in account (verify and link: the number
/// is confirmed on this login, never a new sign-in). Returns true when done.
Future<bool> showVerifyPhoneSheet(BuildContext context, String phone) async {
  final done = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) => Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(ctx).bottom),
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(ctx.l(K.verifyMobileTitle), style: Theme.of(ctx).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 12),
          OtpPanel(
            phone: phone,
            purpose: OtpPurpose.changePhone,
            onVerified: () async {
              if (ctx.mounted) Navigator.pop(ctx, true);
            },
          ),
        ]),
      ),
    ),
  );
  return done == true;
}


/// "Continue with Google": an outlined pill with the Google G, as on the
/// sign-in screens of most apps. Opens Google's sign-in in the browser; when
/// the browser comes back with a session, checks it is a customer account
/// and calls [onSignedIn]. Coming back without signing in just stops the
/// spinner.
class GoogleSignInButton extends ConsumerStatefulWidget {
  const GoogleSignInButton({super.key, required this.onSignedIn, this.label, this.filled = false});
  final Future<void> Function() onSignedIn;

  /// Button text; "Continue with Google" by default.
  final String? label;

  /// A light grey fill instead of a white button (Sign in page).
  final bool filled;

  @override
  ConsumerState<GoogleSignInButton> createState() => _GoogleSignInButtonState();
}

class _GoogleSignInButtonState extends ConsumerState<GoogleSignInButton> with WidgetsBindingObserver {
  StreamSubscription<AuthState>? _sub;
  bool _waiting = false;
  bool _finishing = false;
  AppFailure? _error;
  Timer? _resumeCheck;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _sub = ref.read(retailRepositoryProvider).authChanges.listen((s) {
      if (_waiting && s.event == AuthChangeEvent.signedIn) _finish();
    }, onError: (Object e) {
      // The browser came back with an error (e.g. provider not turned on).
      if (!_waiting || !mounted) return;
      setState(() {
        _waiting = false;
        _error = const AppFailure(FailureKind.server, 'google_unavailable', 'Google sign-in isn\'t available right now.');
      });
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _resumeCheck?.cancel();
    _sub?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back from the browser without a session (closed or cancelled): give the
    // deep link a moment to arrive, then let them try again.
    if (state != AppLifecycleState.resumed || !_waiting) return;
    _resumeCheck?.cancel();
    _resumeCheck = Timer(const Duration(seconds: 4), () {
      if (mounted && _waiting && !_finishing && !ref.read(retailRepositoryProvider).signedIn) setState(() => _waiting = false);
    });
  }

  Future<void> _start() async {
    if (_waiting) return;
    setState(() {
      _waiting = true;
      _error = null;
    });
    try {
      await ref.read(retailRepositoryProvider).startGoogleSignIn();
    } catch (e) {
      if (mounted) {
        setState(() {
          _waiting = false;
          _error = failureOf(e);
        });
      }
    }
  }

  Future<void> _finish() async {
    if (_finishing) return;
    _finishing = true;
    try {
      await ref.read(retailRepositoryProvider).finishGoogleSignIn();
      ref.invalidate(profileProvider);
      await widget.onSignedIn();
    } catch (e) {
      if (mounted) setState(() => _error = failureOf(e));
    } finally {
      _finishing = false;
      if (mounted) setState(() => _waiting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SizedBox(
        height: 56,
        child: OutlinedButton(
          key: const ValueKey('continue-with-google'),
          onPressed: _waiting ? null : _start,
          style: OutlinedButton.styleFrom(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppTheme.fieldRadius)),
            backgroundColor: widget.filled ? t.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5) : null,
            side: BorderSide(color: widget.filled ? t.colorScheme.outlineVariant : t.colorScheme.outline),
            foregroundColor: t.colorScheme.onSurface,
            textStyle: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            if (_waiting)
              const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4))
            else
              const GoogleGLogo(size: 22),
            const SizedBox(width: 12),
            Flexible(child: Text(widget.label ?? l(K.continueWithGoogle), overflow: TextOverflow.ellipsis)),
          ]),
        ),
      ),
      if (_error != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            _error!.code == 'google_unavailable' ? l(K.googleUnavailable) : localizedFailureMessage(l, _error!),
            textAlign: TextAlign.center,
            style: TextStyle(color: t.colorScheme.error),
          ),
        ),
    ]);
  }
}

/// A thin line with OR in the middle, between sign-in choices.
class OrDivider extends StatelessWidget {
  const OrDivider({super.key});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Row(children: [
      const Expanded(child: Divider()),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Text(context.l(K.orLabel), style: t.textTheme.labelMedium?.copyWith(color: t.colorScheme.onSurfaceVariant)),
      ),
      const Expanded(child: Divider()),
    ]);
  }
}

/// The four-colour Google "G", drawn so no image asset is needed.
class GoogleGLogo extends StatelessWidget {
  const GoogleGLogo({super.key, this.size = 22});
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(dimension: size, child: CustomPaint(painter: _GooglePainter()));
}

class _GooglePainter extends CustomPainter {
  static const _blue = Color(0xFF4285F4);
  static const _green = Color(0xFF34A853);
  static const _yellow = Color(0xFFFBBC05);
  static const _red = Color(0xFFEA4335);

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final w = s * 0.2;
    final rect = Rect.fromCircle(center: Offset(s / 2, s / 2), radius: (s - w) / 2);
    double rad(double deg) => deg * 3.1415926535 / 180;
    Paint arc(Color c) => Paint()
      ..color = c
      ..style = PaintingStyle.stroke
      ..strokeWidth = w;
    // Angles clockwise from 3 o'clock; the opening is at the top right.
    canvas.drawArc(rect, rad(0), rad(45), false, arc(_blue));
    canvas.drawArc(rect, rad(45), rad(90), false, arc(_green));
    canvas.drawArc(rect, rad(135), rad(80), false, arc(_yellow));
    canvas.drawArc(rect, rad(215), rad(100), false, arc(_red));
    // The bar of the G.
    canvas.drawRect(Rect.fromLTRB(s / 2, s / 2 - w / 2, s, s / 2 + w / 2), Paint()..color = _blue);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Booking with an account that has no mobile number (e.g. signed up with
/// Google): a popup asks for it before the time is reserved. When codes can
/// go by SMS / WhatsApp the number is verified with a code and linked to this
/// account; otherwise it is saved unverified (as with email sign-in).
/// Returns true once the account has a mobile number.
Future<bool> showAddMobileSheet(BuildContext context) async {
  final done = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) => Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(ctx).bottom),
      child: const SingleChildScrollView(child: AddMobilePanel()),
    ),
  );
  return done == true;
}

class AddMobilePanel extends ConsumerStatefulWidget {
  const AddMobilePanel({super.key});

  @override
  ConsumerState<AddMobilePanel> createState() => _AddMobilePanelState();
}

class _AddMobilePanelState extends ConsumerState<AddMobilePanel> {
  final _form = GlobalKey<FormState>();
  final _phone = TextEditingController();
  String? _verifying;
  bool _saving = false;
  AppFailure? _error;

  @override
  void dispose() {
    _phone.dispose();
    super.dispose();
  }

  Future<void> _next() async {
    if (!_form.currentState!.validate() || _saving) return;
    final phone = normalizeMobile(_phone.text)!;
    final repo = ref.read(retailRepositoryProvider);
    if (repo.canVerifyPhone) {
      setState(() => _verifying = phone);
      return;
    }
    // No SMS / WhatsApp yet: keep the number on the account, unverified.
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await repo.setUnverifiedPhone(phone);
      ref.invalidate(profileProvider);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _error = failureOf(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    final repo = ref.watch(retailRepositoryProvider);
    return Column(key: const ValueKey('add-mobile-sheet'), mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(_verifying == null ? l(K.addMobileTitle) : l(K.verifyMobileTitle),
          style: t.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
      const SizedBox(height: 6),
      if (_verifying == null) Text(l(K.addMobileBody), style: t.textTheme.bodyMedium),
      const SizedBox(height: 16),
      AnimatedSwitcher(
        duration: Motion.medium,
        child: _verifying != null
            ? OtpPanel(
                key: ValueKey(_verifying),
                phone: _verifying!,
                purpose: OtpPurpose.changePhone,
                onChangeNumber: () => setState(() => _verifying = null),
                onVerified: () async {
                  ref.invalidate(profileProvider);
                  if (context.mounted) Navigator.pop(context, true);
                },
              )
            : Form(
                key: _form,
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  MobileField(controller: _phone, autofocus: true, onSubmitted: (_) => _next(), helper: l(K.addMobileHelper)),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        _error!.code == 'phone_in_use' ? l(K.errPhoneInUse) : localizedFailureMessage(l, _error!),
                        style: TextStyle(color: t.colorScheme.error),
                      ),
                    ),
                  const SizedBox(height: 16),
                  GradientButton(
                    key: const ValueKey('add-mobile-continue'),
                    label: repo.canVerifyPhone ? l(K.sendCode) : l(K.continueLabel),
                    icon: repo.canVerifyPhone ? Icons.sms_outlined : Icons.arrow_forward_rounded,
                    busy: _saving,
                    onPressed: _next,
                  ),
                ]),
              ),
      ),
    ]);
  }
}
