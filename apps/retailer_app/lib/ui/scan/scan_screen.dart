import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:shared_data/shared_data.dart' show AppFailure;
import 'package:shared_ui/shared_ui.dart';

import '../../data/place_qr.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../common/fallback.dart';

/// Key of the round Scan button in the bottom bar.
const scanButtonKey = ValueKey('nav-scan');

/// The live camera view. Tests swap it for a fake that "scans" a value.
typedef QrCameraBuilder = Widget Function(BuildContext context, ValueChanged<String> onScan, MobileScannerController? controller);

final qrCameraProvider = Provider<QrCameraBuilder>((ref) => _liveCamera);

Widget _liveCamera(BuildContext context, ValueChanged<String> onScan, MobileScannerController? controller) => MobileScanner(
      controller: controller,
      onDetect: (capture) {
        for (final b in capture.barcodes) {
          final v = b.rawValue;
          if (v != null && v.isNotEmpty) {
            onScan(v);
            return;
          }
        }
      },
      errorBuilder: (context, error) => _CameraError(error: error),
    );

/// Scan a ChargeKaro QR: the sticker on a restaurant counter opens its menu;
/// the sticker on a charger (or station) opens that charger's details.
class ScanScreen extends ConsumerStatefulWidget {
  const ScanScreen({super.key});

  @override
  ConsumerState<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends ConsumerState<ScanScreen> {
  MobileScannerController? _controller;
  bool _busy = false;
  bool _torch = false;
  String? _lastRejected;

  @override
  void initState() {
    super.initState();
    if (identical(ref.read(qrCameraProvider), _liveCamera)) {
      _controller = MobileScannerController(detectionSpeed: DetectionSpeed.noDuplicates, formats: const [BarcodeFormat.qrCode]);
    }
  }

  @override
  void dispose() {
    unawaited(_controller?.dispose());
    super.dispose();
  }

  void _onScan(String raw) {
    if (_busy || !mounted) return;
    final l = context.l;
    final code = PlaceQr.parse(raw);
    if (code == null) {
      // The same wrong QR stays in view: say it once.
      if (_lastRejected == raw) return;
      _lastRejected = raw;
      final messenger = ScaffoldMessenger.of(context);
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(SnackBar(content: Text(PlaceQr.looksLikeBookingQr(raw) ? l(K.scanBookingQr) : l(K.scanNotOurs))));
      return;
    }
    _busy = true;
    unawaited(_controller?.stop());
    context.pushReplacement('/q/$code');
  }

  Future<void> _typeCode() async {
    final l = context.l;
    final text = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l(K.scanTypeCode)),
        content: TextField(
          key: const ValueKey('scan-code-field'),
          controller: text,
          autofocus: true,
          textCapitalization: TextCapitalization.none,
          decoration: InputDecoration(hintText: 'k7m2q9x4c8r1tz', helperText: l(K.scanTypeCodeHint)),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l(K.cancel))),
          FilledButton(key: const ValueKey('scan-code-open'), onPressed: () => Navigator.pop(ctx, text.text), child: Text(l(K.scanOpen))),
        ],
      ),
    );
    if (code == null || code.trim().isEmpty || !mounted) return;
    _lastRejected = null;
    _onScan(code);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    final camera = ref.watch(qrCameraProvider);
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(l(K.scanTitle)),
        actions: [
          if (_controller != null)
            IconButton(
              tooltip: l(K.scanTorch),
              icon: Icon(_torch ? Icons.flash_on_rounded : Icons.flash_off_rounded),
              onPressed: () async {
                await _controller?.toggleTorch();
                if (mounted) setState(() => _torch = !_torch);
              },
            ),
        ],
      ),
      body: Stack(fit: StackFit.expand, children: [
        camera(context, _onScan, _controller),
        // Square frame in the middle; the rest dimmed.
        IgnorePointer(
          child: LayoutBuilder(builder: (context, c) {
            final side = (c.maxWidth * 0.68).clamp(180.0, 320.0);
            return Stack(children: [
              ColorFiltered(
                colorFilter: ColorFilter.mode(Colors.black.withValues(alpha: 0.55), BlendMode.srcOut),
                child: Stack(children: [
                  Container(decoration: const BoxDecoration(color: Colors.transparent, backgroundBlendMode: BlendMode.dstOut)),
                  Center(
                    child: Container(width: side, height: side, decoration: BoxDecoration(color: Colors.black, borderRadius: BorderRadius.circular(24))),
                  ),
                ]),
              ),
              Center(
                child: Container(
                  width: side,
                  height: side,
                  decoration: BoxDecoration(border: Border.all(color: Brand.green, width: 3), borderRadius: BorderRadius.circular(24)),
                ),
              ),
            ]);
          }),
        ),
        Positioned(
          left: 24,
          right: 24,
          bottom: 32,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(
              l(K.scanHint),
              textAlign: TextAlign.center,
              style: t.textTheme.titleSmall?.copyWith(color: Colors.white, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              key: const ValueKey('scan-type-code'),
              style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Colors.white70)),
              onPressed: _typeCode,
              icon: const Icon(Icons.keyboard_rounded),
              label: Text(l(K.scanTypeCode)),
            ),
          ]),
        ),
      ]),
    );
  }
}

class _CameraError extends StatelessWidget {
  const _CameraError({required this.error});
  final MobileScannerException error;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final denied = error.errorCode == MobileScannerErrorCode.permissionDenied;
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(denied ? Icons.no_photography_rounded : Icons.videocam_off_rounded, color: Colors.white70, size: 48),
            const SizedBox(height: 12),
            Text(denied ? l(K.scanCameraDenied) : l(K.scanCameraError), textAlign: TextAlign.center, style: const TextStyle(color: Colors.white)),
          ]),
        ),
      ),
    );
  }
}

/// /q/<code>: asks the server what the code opens, then goes there.
class QrResolveScreen extends ConsumerStatefulWidget {
  const QrResolveScreen({super.key, required this.code});
  final String code;

  @override
  ConsumerState<QrResolveScreen> createState() => _QrResolveScreenState();
}

class _QrResolveScreenState extends ConsumerState<QrResolveScreen> {
  Object? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_resolve());
  }

  Future<void> _resolve() async {
    setState(() => _error = null);
    try {
      final target = await ref.read(retailRepositoryProvider).resolvePlaceQr(widget.code);
      if (!mounted) return;
      context.pushReplacement(PlaceQr.route(target));
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final e = _error;
    final notFound = e is AppFailure && e.code == 'qr_not_found';
    return Scaffold(
      appBar: AppBar(title: Text(l(K.scanTitle))),
      body: e == null
          ? Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const CircularProgressIndicator(),
                const SizedBox(height: 12),
                Text(l(K.scanOpening)),
              ]),
            )
          : notFound
              ? FallbackView(
                  icon: Icons.qr_code_2_rounded,
                  title: l(K.scanNotFoundTitle),
                  message: l(K.scanNotFoundBody),
                  tone: StatusTone.warning,
                  actions: [FallbackAction(l(K.scanAgain), () => context.pushReplacement('/scan'), icon: Icons.qr_code_scanner_rounded, primary: true)],
                )
              : FailureView(error: e, onRetry: _resolve),
    );
  }
}
