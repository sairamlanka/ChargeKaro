import 'package:http/http.dart' as http;

import 'pinned_http_stub.dart' if (dart.library.io) 'pinned_http_io.dart' as pinned;
import 'request_headers.dart';

/// The HTTP client handed to Supabase.initialize:
///  * adds replay-protection headers to Edge Function calls (/functions/v1/);
///  * with [pinCertificates] (dart-define CERT_PINNING=true, Android/iOS
///    only) trusts only the root CAs in pinned_roots.dart for TLS, so a
///    user-installed or rogue CA cannot read the traffic.
class SecureHttpClient extends http.BaseClient {
  SecureHttpClient({bool pinCertificates = false, http.Client? inner})
      : _inner = inner ?? (pinCertificates ? pinned.pinnedClient() : http.Client());

  /// CERT_PINNING=true at build time turns pinning on.
  factory SecureHttpClient.fromEnvironment() =>
      SecureHttpClient(pinCertificates: const bool.fromEnvironment('CERT_PINNING'));

  final http.Client _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.url.path.contains('/functions/v1/')) {
      request.headers.addAll(await RequestHeaders.build());
    }
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}
