import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'pinned_roots.dart';

/// An HTTP client that trusts only [pinnedRootsPem] (not the device store).
http.Client pinnedClient() {
  final context = SecurityContext(withTrustedRoots: false)..setTrustedCertificatesBytes(utf8.encode(pinnedRootsPem));
  final client = HttpClient(context: context)..badCertificateCallback = (cert, host, port) => false;
  return IOClient(client);
}
