import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:shared_validation/shared_validation.dart';

import '../../data/models.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../common/fallback.dart';
import '../common/format.dart';

/// Key for "the email sheet was handled" for this customer and address
/// (`none` while they have no email).
String emailPromptKey(CustomerProfile p) => '${p.id}:${p.contactEmail?.toLowerCase() ?? 'none'}';

/// The Profile tab shows a small amber dot when the email is unverified, or
/// when there is no email and the "Add your email" sheet was not answered yet.
final emailNeedsVerificationProvider = Provider<bool>((ref) {
  final p = ref.watch(profileProvider).value;
  if (p == null) return false;
  if (p.contactEmail != null) return !p.emailVerified;
  ref.watch(_emailPromptVersion);
  return !ref.read(localStoreProvider).emailPromptShown(emailPromptKey(p));
});

/// Bumped when a prompt is marked shown, so the dot updates.
final _emailPromptVersion = NotifierProvider<_Counter, int>(_Counter.new);

class _Counter extends Notifier<int> {
  @override
  int build() => 0;
  void bump() => state++;
}

/// Records that the email sheet (or the in-flow email step) was handled for
/// this customer and address, so it is not shown again.
Future<void> markEmailPromptShown(WidgetRef ref, CustomerProfile p) async {
  await ref.read(localStoreProvider).markEmailPromptShown(emailPromptKey(p));
  ref.read(_emailPromptVersion.notifier).bump();
}

/// Profile tab icon with the amber dot.
class ProfileTabIcon extends ConsumerWidget {
  const ProfileTabIcon({super.key, required this.selected});
  final bool selected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final icon = Icon(selected ? Icons.person_rounded : Icons.person_outline_rounded);
    if (!ref.watch(emailNeedsVerificationProvider)) return icon;
    return Badge(key: const ValueKey('email-dot'), smallSize: 8, backgroundColor: Colors.amber.shade700, child: icon);
  }
}

/// Next to the email in Profile: "Not verified · Verify", "Verified", or
/// "Add email" when there is none.
class EmailVerificationChip extends StatelessWidget {
  const EmailVerificationChip({super.key, required this.profile, this.onAdd});
  final CustomerProfile profile;
  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    if (profile.contactEmail == null) {
      if (onAdd == null) return const SizedBox.shrink();
      return TextButton.icon(
        key: const ValueKey('add-email'),
        style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: EdgeInsets.zero),
        onPressed: onAdd,
        icon: const Icon(Icons.add_rounded, size: 18),
        label: Text(l(K.emailAddAction)),
      );
    }
    if (profile.emailVerified) {
      return StatusChip(l(K.emailVerified), tone: StatusTone.success, icon: Icons.verified_rounded);
    }
    return Wrap(spacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
      StatusChip(l(K.emailNotVerified), tone: StatusTone.warning, icon: Icons.error_outline_rounded),
      TextButton(
        key: const ValueKey('verify-email'),
        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
        onPressed: () => context.push('/profile/verify-email'),
        child: Text(l(K.emailVerifyAction)),
      ),
    ]);
  }
}

/// After login (in the app shell): once per address, a bottom sheet asks to
/// verify the email, or to add one when there is none. Shows nothing itself.
class EmailVerifyPrompt extends ConsumerStatefulWidget {
  const EmailVerifyPrompt({super.key});

  @override
  ConsumerState<EmailVerifyPrompt> createState() => _EmailVerifyPromptState();
}

class _EmailVerifyPromptState extends ConsumerState<EmailVerifyPrompt> {
  String? _askedFor;

  @override
  Widget build(BuildContext context) {
    final p = ref.watch(profileProvider).value;
    if (p != null && _askedFor != emailPromptKey(p)) {
      _askedFor = emailPromptKey(p);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) askToVerifyEmail(context, ref, p);
      });
    }
    return const SizedBox.shrink();
  }
}

/// The one-time sheet: "Verify your email" (Send code / Later), or "Add your
/// email" (field, Send code / Later) when there is none.
Future<void> askToVerifyEmail(BuildContext context, WidgetRef ref, CustomerProfile p) async {
  if (p.emailVerified) return;
  final store = ref.read(localStoreProvider);
  if (store.emailPromptShown(emailPromptKey(p))) return;
  final l = context.l;
  final email = p.contactEmail;
  final result = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) => _EmailSheet(email: email),
  );
  await markEmailPromptShown(ref, p);
  if (result == null || !context.mounted) return;
  if (email == null) {
    // Save the new address first; the verify screen sends the code to it.
    try {
      await ref.read(retailRepositoryProvider).updateProfile(receiptEmail: result);
      ref.invalidate(profileProvider);
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(localizedFailureMessage(l, failureOf(e)))));
      }
      return;
    }
  }
  if (context.mounted) unawaited(context.push('/profile/verify-email?send=1'));
}

class _EmailSheet extends StatefulWidget {
  const _EmailSheet({required this.email});
  final String? email;

  @override
  State<_EmailSheet> createState() => _EmailSheetState();
}

class _EmailSheetState extends State<_EmailSheet> {
  final _form = GlobalKey<FormState>();
  final _c = TextEditingController();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final adding = widget.email == null;
    return Padding(
      padding: EdgeInsets.fromLTRB(24, 0, 24, 24 + MediaQuery.viewInsetsOf(context).bottom),
      child: Form(
        key: _form,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Icon(adding ? Icons.alternate_email_rounded : Icons.mark_email_unread_outlined, size: 40, color: Colors.amber.shade800),
          const SizedBox(height: 12),
          Text(l(adding ? K.emailAddTitle : K.emailVerifyTitle), textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          Text(adding ? l(K.emailAddBody) : l(K.emailVerifyBody, {'email': widget.email}), textAlign: TextAlign.center),
          if (adding) ...[
            const SizedBox(height: 16),
            TextFormField(
              key: const ValueKey('email-sheet-field'),
              controller: _c,
              keyboardType: TextInputType.emailAddress,
              autofillHints: const [AutofillHints.email],
              decoration: InputDecoration(labelText: l(K.email), prefixIcon: const Icon(Icons.alternate_email_rounded)),
              validator: (v) => (v == null || v.trim().isEmpty || Validators.email(v) != null) ? l(K.emailInvalid) : null,
            ),
          ],
          const SizedBox(height: 20),
          FilledButton(
            key: const ValueKey('email-sheet-send'),
            onPressed: () {
              if (adding && !_form.currentState!.validate()) return;
              Navigator.pop(context, adding ? _c.text.trim() : widget.email);
            },
            child: Text(l(K.emailVerifySend)),
          ),
          TextButton(key: const ValueKey('email-sheet-later'), onPressed: () => Navigator.pop(context), child: Text(l(K.emailVerifyLater))),
        ]),
      ),
    );
  }
}

/// Send a code, type it in 6 boxes, done. Used by the Verify email screen and
/// inline in the booking flow (with "Verify later").
class EmailCodeStep extends ConsumerStatefulWidget {
  const EmailCodeStep({super.key, required this.email, required this.onVerified, this.sendNow = false, this.onLater});
  final String email;
  final Future<void> Function() onVerified;
  final bool sendNow;

  /// Shows "Verify later" when set.
  final Future<void> Function()? onLater;

  @override
  ConsumerState<EmailCodeStep> createState() => _EmailCodeStepState();
}

class _EmailCodeStepState extends ConsumerState<EmailCodeStep> {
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
    if (widget.sendNow) WidgetsBinding.instance.addPostFrameCallback((_) => _send());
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
    if (_sending) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      final alreadyVerified = await ref.read(retailRepositoryProvider).sendEmailCode();
      if (!mounted) return;
      if (alreadyVerified) {
        ref.invalidate(profileProvider);
        await widget.onVerified();
        return;
      }
      setState(() => _sentAt = DateTime.now());
      _focus.requestFocus();
    } catch (e) {
      if (mounted) setState(() => _error = failureOf(e));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _confirm() async {
    final code = _code.text.trim();
    if (code.length != 6 || _checking) return;
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      await ref.read(retailRepositoryProvider).confirmEmailCode(code);
      ref.invalidate(profileProvider);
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
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Icon(Icons.mark_email_unread_outlined, size: 48, color: t.colorScheme.primary),
      const SizedBox(height: 12),
      Text(
        _sentAt == null ? l(K.emailVerifyBody, {'email': widget.email}) : l(K.emailCodeSentTo, {'email': widget.email}),
        textAlign: TextAlign.center,
      ),
      const SizedBox(height: 20),
      if (_sentAt == null)
        GradientButton(label: l(K.emailVerifySend), icon: Icons.send_rounded, busy: _sending, onPressed: _send)
      else ...[
        CodeBoxes(controller: _code, focusNode: _focus, enabled: !_checking, onChanged: (_) {
          setState(() {});
          if (_code.text.length == 6) _confirm();
        }),
        const SizedBox(height: 16),
        GradientButton(label: l(K.verify), busy: _checking, onPressed: _code.text.length == 6 ? _confirm : null),
        const SizedBox(height: 8),
        Center(
          child: TextButton(
            onPressed: _waitLeft > Duration.zero || _sending ? null : _send,
            child: Text(_waitLeft > Duration.zero ? l(K.emailCodeResendIn, {'t': RFmt(l).countdown(_waitLeft)}) : l(K.emailCodeResend)),
          ),
        ),
      ],
      if (_error != null)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(localizedFailureMessage(l, _error!), textAlign: TextAlign.center, style: TextStyle(color: t.colorScheme.error)),
        ),
      if (widget.onLater != null)
        Center(
          child: TextButton(
            key: const ValueKey('verify-later'),
            onPressed: _checking ? null : () => widget.onLater!(),
            child: Text(l(K.emailVerifyLaterLink)),
          ),
        ),
    ]);
  }
}

/// Profile → Verify: the code step, then "Your email is verified".
class VerifyEmailScreen extends ConsumerStatefulWidget {
  const VerifyEmailScreen({super.key, this.sendNow = false});
  final bool sendNow;

  @override
  ConsumerState<VerifyEmailScreen> createState() => _VerifyEmailScreenState();
}

class _VerifyEmailScreenState extends ConsumerState<VerifyEmailScreen> {
  bool _done = false;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    final email = ref.watch(profileProvider).value?.contactEmail ?? '';
    final body = _done
        ? Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.verified_rounded, size: 64, color: Colors.green),
            const SizedBox(height: 12),
            Text(l(K.emailVerifiedDone), style: t.textTheme.titleLarge, textAlign: TextAlign.center),
            const SizedBox(height: 4),
            Text(email, textAlign: TextAlign.center),
            const SizedBox(height: 24),
            FilledButton(onPressed: () => context.canPop() ? context.pop() : context.go('/profile'), child: Text(l(K.done))),
          ])
        : EmailCodeStep(
            email: email,
            sendNow: widget.sendNow,
            onVerified: () async {
              if (mounted) setState(() => _done = true);
            },
          );
    return Scaffold(
      appBar: AppBar(title: Text(l(K.emailVerifyTitle))),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: SingleChildScrollView(padding: const EdgeInsets.all(24), child: body),
          ),
        ),
      ),
    );
  }
}

/// Six boxes for a 6-digit code, typed into one hidden field (so paste and
/// autofill work).
class CodeBoxes extends StatelessWidget {
  const CodeBoxes({super.key, required this.controller, required this.focusNode, required this.onChanged, this.enabled = true});
  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final text = controller.text;
    return GestureDetector(
      onTap: () => focusNode.requestFocus(),
      child: Stack(alignment: Alignment.center, children: [
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          for (var i = 0; i < 6; i++)
            Container(
              width: 44,
              height: 54,
              margin: const EdgeInsets.symmetric(horizontal: 4),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  width: i == text.length ? 2 : 1,
                  color: i == text.length ? t.colorScheme.primary : t.colorScheme.outline,
                ),
              ),
              child: Text(i < text.length ? text[i] : '', style: t.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
            ),
        ]),
        Opacity(
          opacity: 0,
          child: TextField(
            key: const ValueKey('code-input'),
            controller: controller,
            focusNode: focusNode,
            enabled: enabled,
            autofocus: true,
            keyboardType: TextInputType.number,
            autofillHints: const [AutofillHints.oneTimeCode],
            maxLength: 6,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: const InputDecoration(counterText: ''),
            onChanged: onChanged,
          ),
        ),
      ]),
    );
  }
}
