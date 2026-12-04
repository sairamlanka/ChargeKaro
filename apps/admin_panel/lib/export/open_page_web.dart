import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// Opens [html] in a new tab. False when the browser blocked the tab.
Future<bool> openHtml(String html) async {
  final bytes = Uint8List.fromList(utf8.encode(html));
  final blob = web.Blob(<JSAny>[bytes.toJS].toJS, web.BlobPropertyBag(type: 'text/html;charset=utf-8'));
  final url = web.URL.createObjectURL(blob);
  final w = web.window.open(url, '_blank');
  return w != null;
}
