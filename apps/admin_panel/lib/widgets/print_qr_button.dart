import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../export/qr_stickers.dart';

/// "Print QR" on a restaurant or station page: fetches the place codes,
/// then opens a print-ready sticker sheet.
class PrintQrButton extends ConsumerStatefulWidget {
  const PrintQrButton({super.key, required this.label, required this.fileName, required this.stickers, this.buttonKey = const ValueKey('print-qr')});
  final String label;
  final Key buttonKey;
  final String fileName;
  final Future<List<QrSticker>> Function(PlaceQrFetcher fetch) stickers;

  @override
  ConsumerState<PrintQrButton> createState() => _PrintQrButtonState();
}

class _PrintQrButtonState extends ConsumerState<PrintQrButton> {
  bool _busy = false;

  Future<void> _print() async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final list = await widget.stickers(ref.read(placeQrFetcherProvider));
      final how = await ref.read(stickerSheetOpenerProvider)(widget.fileName, stickerSheetHtml(list));
      messenger.showSnackBar(SnackBar(
        content: Text(switch (how) {
          'opened' => '${list.length} sticker${list.length == 1 ? '' : 's'} opened in a new tab for printing',
          'downloaded' => 'Sticker sheet downloaded. Open it and print.',
          _ => 'Printing is available in the web admin panel',
        }),
      ));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Could not make the QR stickers: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
        key: widget.buttonKey,
        onPressed: _busy ? null : _print,
        icon: _busy
            ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.qr_code_2_rounded),
        label: Text(widget.label),
      );
}
