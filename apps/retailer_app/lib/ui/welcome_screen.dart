import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../state/providers.dart';
import 'auth/auth_screen.dart';

/// Shown once, on the first launch of a device that isn't signed in:
/// Sign in (with Create account) or "Skip for now". Skipping opens the app as
/// before; booking then asks for sign-in. Android back works like Skip.
class WelcomeScreen extends ConsumerWidget {
  const WelcomeScreen({super.key});

  Future<void> _done(BuildContext context, WidgetRef ref) async {
    await ref.read(localStoreProvider).setWelcomeSeen();
    if (context.mounted) context.go('/');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => AuthScreen(
        onSkip: () => _done(context, ref),
        onSignedIn: () async {
          ref.invalidate(myBookingsProvider);
          await _done(context, ref);
        },
      );
}
