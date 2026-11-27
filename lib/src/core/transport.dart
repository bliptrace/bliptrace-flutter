import 'dart:convert';

import 'package:http/http.dart' as http;

/// Sends one envelope; returns the HTTP status, or null when the network failed.
abstract class Transport {
  Future<int?> send(Uri uri, String key, Map<String, Object?> envelope);
}

class HttpTransport implements Transport {
  HttpTransport({http.Client? client, this.timeout = const Duration(seconds: 5)})
      : _client = client ?? http.Client();

  final http.Client _client;
  final Duration timeout;

  @override
  Future<int?> send(Uri uri, String key, Map<String, Object?> envelope) async {
    try {
      final res = await _client
          .post(uri,
              headers: {'X-Ingest-Key': key, 'Content-Type': 'application/json'},
              body: jsonEncode(envelope))
          .timeout(timeout);
      return res.statusCode;
    } catch (_) {
      return null;
    }
  }
}
