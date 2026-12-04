import 'package:http/http.dart' as http;

/// Web: the browser does TLS; nothing to pin here.
http.Client pinnedClient() => http.Client();
