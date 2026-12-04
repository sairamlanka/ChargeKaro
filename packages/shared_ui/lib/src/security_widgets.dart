import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_data/shared_data.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthenticatorAssuranceLevels;

/// Blocks screenshots, screen recording and the recent-apps preview (Android
/// FLAG_SECURE) while [child] is on screen. Used on OTP and payment screens.
class SecureScreen extends StatefulWidget {
  const SecureScreen({super.key, required this.child});
  final Widget child;

  @override
  State<SecureScreen> createState() => _SecureScreenState();
}

class _SecureScreenState extends State<SecureScreen> {
  @override
  void initState() {
    super.initState();
    AppSecurity.acquireSecureScreen();
  }

  @override
  void dispose() {
    AppSecurity.releaseSecureScreen();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Two-factor sign-in gate for the admin and business apps. Admins and
/// business owners must set up an authenticator app (Google Authenticator,
/// Microsoft Authenticator ...) and enter its 6-digit code at every new
/// sign-in. Anyone who already set one up is asked for it too. Everyone else
/// goes straight to [child]. The database enforces the same rule.
class TwoFactorGate extends ConsumerStatefulWidget {
  const TwoFactorGate({super.key, required this.child, this.appName = 'ChargeKaro'});
  final Widget child;
  final String appName;

  @override
  ConsumerState<TwoFactorGate> createState() => _TwoFactorGateState();
}

enum _GateState { loading, enroll, verify, open, error }

class _TwoFactorGateState extends ConsumerState<TwoFactorGate> {
  _GateState _state = _GateState.loading;
  String? _error;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    setState(() {
      _state = _GateState.loading;
      _error = null;
    });
    final auth = ref.read(authRepositoryProvider);
    try {
      final aal = auth.assurance();
      if (aal.currentLevel == AuthenticatorAssuranceLevels.aal2) {
        if (mounted) setState(() => _state = _GateState.open);
        return;
      }
      final req = await auth.securityRequirements();
      final hasFactor = req.hasVerifiedFactor || aal.nextLevel == AuthenticatorAssuranceLevels.aal2;
      if (!mounted) return;
      setState(() => _state = hasFactor ? _GateState.verify : (req.mfaMandatory ? _GateState.enroll : _GateState.open));
    } on AppFailure catch (f) {
      if (mounted) {
        setState(() {
          _state = _GateState.error;
          _error = f.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => switch (_state) {
        _GateState.open => widget.child,
        _GateState.loading => const Scaffold(body: Center(child: CircularProgressIndicator())),
        _GateState.enroll => TotpEnrollView(appName: widget.appName, onDone: _check),
        _GateState.verify => TotpVerifyView(onDone: _check),
        _GateState.error => _GateFrame(
            title: 'Could not check your sign-in',
            children: [
              Text(_error ?? 'Please try again.'),
              const SizedBox(height: 16),
              FilledButton(onPressed: _check, child: const Text('Try again')),
            ],
          ),
      };
}

class _GateFrame extends ConsumerWidget {
  const _GateFrame({required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Two-step sign-in'),
        actions: [
          TextButton(
            onPressed: () => ref.read(authRepositoryProvider).signOut(),
            child: const Text('Sign out'),
          ),
        ],
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(Icons.verified_user_rounded, size: 48, color: t.colorScheme.primary),
                const SizedBox(height: 12),
                Text(title, style: t.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700), textAlign: TextAlign.center),
                const SizedBox(height: 16),
                ...children,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A 6-digit code field.
class _CodeField extends StatelessWidget {
  const _CodeField({required this.controller, required this.onSubmit, this.error});
  final TextEditingController controller;
  final VoidCallback onSubmit;
  final String? error;

  @override
  Widget build(BuildContext context) => TextField(
        key: const ValueKey('totp-code'),
        controller: controller,
        autofocus: true,
        keyboardType: TextInputType.number,
        maxLength: 6,
        textAlign: TextAlign.center,
        style: const TextStyle(fontSize: 28, letterSpacing: 8, fontWeight: FontWeight.w700),
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        autofillHints: const [AutofillHints.oneTimeCode],
        decoration: InputDecoration(counterText: '', hintText: '123456', errorText: error),
        onSubmitted: (_) => onSubmit(),
      );
}

/// First time: set up an authenticator app.
class TotpEnrollView extends ConsumerStatefulWidget {
  const TotpEnrollView({super.key, required this.onDone, this.appName = 'ChargeKaro'});
  final VoidCallback onDone;
  final String appName;

  @override
  ConsumerState<TotpEnrollView> createState() => _TotpEnrollViewState();
}

class _TotpEnrollViewState extends ConsumerState<TotpEnrollView> {
  final _code = TextEditingController();
  ({String factorId, String secret, String uri})? _factor;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    try {
      final f = await ref.read(authRepositoryProvider).enrollTotp(friendlyName: '${widget.appName} ${DateTime.now().toIso8601String().substring(0, 16)}');
      if (mounted) setState(() => _factor = f);
    } on AppFailure catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _verify() async {
    final f = _factor;
    if (f == null || _code.text.length != 6 || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(authRepositoryProvider).verifyTotp(f.factorId, _code.text);
      widget.onDone();
    } on AppFailure {
      if (mounted) setState(() => _error = 'That code did not work. Check the time on your phone and try the newest code.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final f = _factor;
    final t = Theme.of(context);
    return SecureScreen(
      child: _GateFrame(
        title: 'Set up two-step sign-in',
        children: [
          Text(
            'Admin and owner accounts need a second step. Install an authenticator app '
            '(Google Authenticator or Microsoft Authenticator), then:',
            style: t.textTheme.bodyMedium,
          ),
          const SizedBox(height: 12),
          const Text('1. In the app, tap + and "Scan a QR code" (or "Enter a setup key").'),
          const Text('2. Scan the code below, or type the key.'),
          const Text('3. Enter the 6-digit code the app shows.'),
          const SizedBox(height: 16),
          if (f == null && _error == null) const Center(child: CircularProgressIndicator()),
          if (f != null) ...[
            Center(
              child: Container(
                color: Colors.white,
                padding: const EdgeInsets.all(12),
                child: QrImageView(data: f.uri, size: 200, backgroundColor: Colors.white),
              ),
            ),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: SelectableText(f.secret, style: const TextStyle(fontFamily: 'monospace', letterSpacing: 1.5))),
              IconButton(
                tooltip: 'Copy key',
                icon: const Icon(Icons.copy_rounded),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: f.secret));
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Key copied')));
                },
              ),
            ]),
            const SizedBox(height: 16),
            _CodeField(controller: _code, onSubmit: _verify, error: _error),
            const SizedBox(height: 12),
            FilledButton(onPressed: _busy ? null : _verify, child: Text(_busy ? 'Checking...' : 'Turn on two-step sign-in')),
          ],
          if (f == null && _error != null) ...[
            Text(_error!, style: TextStyle(color: t.colorScheme.error)),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: () {
                setState(() => _error = null);
                _start();
              },
              child: const Text('Try again'),
            ),
          ],
        ],
      ),
    );
  }
}

/// Later sign-ins: enter the current code.
class TotpVerifyView extends ConsumerStatefulWidget {
  const TotpVerifyView({super.key, required this.onDone});
  final VoidCallback onDone;

  @override
  ConsumerState<TotpVerifyView> createState() => _TotpVerifyViewState();
}

class _TotpVerifyViewState extends ConsumerState<TotpVerifyView> {
  final _code = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _verify() async {
    if (_code.text.length != 6 || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final auth = ref.read(authRepositoryProvider);
    try {
      final factors = await auth.verifiedTotpFactors();
      if (factors.isEmpty) {
        widget.onDone();
        return;
      }
      AppFailure? last;
      for (final f in factors) {
        try {
          await auth.verifyTotp(f.id, _code.text);
          widget.onDone();
          return;
        } on AppFailure catch (e) {
          last = e;
        }
      }
      throw last!;
    } on AppFailure {
      if (mounted) setState(() => _error = 'That code did not work. Try the newest code in your authenticator app.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => SecureScreen(
        child: _GateFrame(
          title: 'Enter your authenticator code',
          children: [
            const Text('Open your authenticator app and enter the 6-digit code for ChargeKaro.'),
            const SizedBox(height: 16),
            _CodeField(controller: _code, onSubmit: _verify, error: _error),
            const SizedBox(height: 12),
            FilledButton(onPressed: _busy ? null : _verify, child: Text(_busy ? 'Checking...' : 'Continue')),
            const SizedBox(height: 12),
            const Text(
              'Lost your phone? Ask another admin (or ChargeKaro support for owners) to reset your two-step sign-in.',
              style: TextStyle(fontSize: 12),
            ),
          ],
        ),
      );
}

/// Shown once per sign-in on Android: the root/emulator check and Play
/// Integrity report (log only). Put it high in the signed-in tree.
class DeviceReporter extends ConsumerStatefulWidget {
  const DeviceReporter({super.key, required this.app, required this.child});
  final String app;
  final Widget child;

  @override
  ConsumerState<DeviceReporter> createState() => _DeviceReporterState();
}

class _DeviceReporterState extends ConsumerState<DeviceReporter> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      try {
        AppSecurity.reportDevice(ref.read(supabaseClientProvider), app: widget.app);
      } catch (_) {
        // No Supabase client (tests, previews): nothing to report.
      }
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
