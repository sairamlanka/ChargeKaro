import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_ui/shared_ui.dart';

import '../../data/models.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import 'phone_verification.dart';

/// After a paid booking: "Secure your account" when the mobile (and SMS or
/// WhatsApp is on) or the email is not verified. Payment never waits for
/// this. At most once per booking; "Later" three times and it stops (the
/// Profile chip and dot stay). Mobile first, then the email.
class AccountVerifyPrompt extends ConsumerStatefulWidget {
  const AccountVerifyPrompt({super.key, required this.bookingId});
  final String bookingId;

  static const maxDismissals = 3;

  @override
  ConsumerState<AccountVerifyPrompt> createState() => _AccountVerifyPromptState();
}

class _AccountVerifyPromptState extends ConsumerState<AccountVerifyPrompt> {
  bool _asked = false;

  Future<void> _maybeAsk(CustomerProfile? profile) async {
    if (_asked || !mounted) return;
    _asked = true;
    final repo = ref.read(retailRepositoryProvider);
    final store = ref.read(localStoreProvider);
    if (!repo.signedIn) return;
    if (store.verifyPromptShownFor(widget.bookingId) || store.verifyPromptDismissals() >= AccountVerifyPrompt.maxDismissals) return;
    final phone = repo.sessionPhone;
    final needsPhone = repo.canVerifyPhone && phone != null && !repo.sessionPhoneVerified;
    final needsEmail = profile != null && profile.contactEmail != null && !profile.emailVerified;
    if (!needsPhone && !needsEmail) return;

    final l = context.l;
    final verify = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (ctx) {
        final t = Theme.of(ctx);
        return Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Icon(Icons.verified_user_outlined, size: 44, color: Brand.green),
            const SizedBox(height: 10),
            Text(l(K.secureAccountTitle), textAlign: TextAlign.center, style: t.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 6),
            Text(
              needsPhone ? l(K.secureAccountPhoneBody) : l(K.secureAccountEmailBody),
              textAlign: TextAlign.center,
              style: t.textTheme.bodyMedium,
            ),
            const SizedBox(height: 18),
            FilledButton(
              key: const ValueKey('secure-verify'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(l(K.verifyNow)),
            ),
            const SizedBox(height: 6),
            TextButton(key: const ValueKey('secure-later'), onPressed: () => Navigator.pop(ctx, false), child: Text(l(K.later))),
          ]),
        );
      },
    );
    await store.markVerifyPromptShown(widget.bookingId, dismissed: verify != true);
    if (verify != true || !mounted) return;

    if (needsPhone) {
      final ok = await showVerifyPhoneSheet(context, phone);
      if (!mounted) return;
      if (ok) ref.invalidate(profileProvider);
      if (!ok || !needsEmail) return;
    }
    if (needsEmail && mounted) unawaited(context.push('/profile/verify-email?send=1'));
  }

  @override
  Widget build(BuildContext context) {
    // Once the signed-in id and the profile are known (or failed to load).
    final id = ref.watch(customerIdProvider);
    final profile = ref.watch(profileProvider);
    if (!_asked && id.hasValue && !profile.isLoading) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _maybeAsk(profile.value));
    }
    return const SizedBox.shrink();
  }
}
