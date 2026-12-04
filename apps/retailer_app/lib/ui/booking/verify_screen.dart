import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_ui/shared_ui.dart';

import '../../l10n/l10n.dart';
import '../../state/booking_flow.dart';
import '../../state/providers.dart';
import '../profile/verify_email_screen.dart';
import '../common/widgets.dart';
import 'details_screen.dart';
import 'flow_widgets.dart';
import 'phone_verification.dart';
import 'reserve.dart';

/// Step 3: confirm the mobile number, then reserve and go to payment.
/// Verifying signs the customer in,
/// creating the account the first time and reusing it afterwards, so the
/// same number never ends up with two accounts. When an email was given, its
/// code follows straight away ("Verify later" skips it; booking never waits).
class VerifyScreen extends ConsumerStatefulWidget {
  const VerifyScreen({super.key, this.reserve = reserveDraft});

  /// Reserves the draft and moves on to payment (replaced in tests).
  final Future<bool> Function(BuildContext context, WidgetRef ref, {bool recordConsents}) reserve;

  @override
  ConsumerState<VerifyScreen> createState() => _VerifyScreenState();
}

class _VerifyScreenState extends ConsumerState<VerifyScreen> {
  /// Set after the phone code when the email still needs its code.
  String? _emailToVerify;

  Future<void> _afterPhone(BookingDraft draft) async {
    await reconcileProfile(context, ref, enteredName: draft.fullName, email: draft.email);
    if (!mounted) return;
    final email = draft.email.trim();
    if (email.isNotEmpty) {
      final profile = await ref.read(retailRepositoryProvider).profile().catchError((_) => null);
      if (!mounted) return;
      if (profile != null && profile.contactEmail != null && !profile.emailVerified) {
        // Handled here, so the after-login sheet does not ask again.
        await markEmailPromptShown(ref, profile);
        if (mounted) setState(() => _emailToVerify = profile.contactEmail);
        return;
      }
    }
    await widget.reserve(context, ref);
  }

  Future<void> _continue() async {
    if (mounted) await widget.reserve(context, ref);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    final draft = ref.watch(bookingFlowProvider);
    if (draft == null || draft.phone.isEmpty) return const NoDraftView();
    return Scaffold(
      appBar: AppBar(
          title: Text(l(_emailToVerify == null && !ref.read(retailRepositoryProvider).emailSignIn ? K.verifyMobile : K.emailVerifyTitle))),
      body: Column(
        children: [
          const StepProgress(step: 2),
          Expanded(
            child: PageBody(
              children: [
                DraftSummaryCard(draft: draft),
                const SizedBox(height: 24),
                // Phone first; the email step brings its own heading.
                if (_emailToVerify == null && !ref.read(retailRepositoryProvider).emailSignIn) ...[
                  Center(
                    child: Container(
                      width: 72,
                      height: 72,
                      decoration: BoxDecoration(gradient: Brand.gradient, borderRadius: BorderRadius.circular(24)),
                      child: const Icon(Icons.sms_rounded, color: Colors.white, size: 34),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    l(K.verifyTitle),
                    textAlign: TextAlign.center,
                    style: t.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 6),
                  Text(l(K.verifyWhy), textAlign: TextAlign.center, style: t.textTheme.bodyMedium),
                  const SizedBox(height: 20),
                ],
                if (ref.read(retailRepositoryProvider).emailSignIn)
                  // Email sign-in: the email code signs in (and verifies the email).
                  EmailOtpPanel(
                    email: draft.email.trim().toLowerCase(),
                    phone: draft.phone,
                    name: draft.fullName,
                    onChangeEmail: () => context.pop(),
                    onVerified: () async {
                      await reconcileProfile(context, ref, enteredName: draft.fullName, email: draft.email);
                      if (context.mounted) await widget.reserve(context, ref);
                    },
                  )
                else if (_emailToVerify == null)
                  OtpPanel(
                    phone: draft.phone,
                    whatsappOptIn: draft.whatsappOptIn,
                    onChangeNumber: () => context.pop(),
                    onVerified: () => _afterPhone(draft),
                  )
                else
                  EmailCodeStep(
                    key: const ValueKey('booking-email-step'),
                    email: _emailToVerify!,
                    sendNow: true,
                    onVerified: _continue,
                    onLater: _continue,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
