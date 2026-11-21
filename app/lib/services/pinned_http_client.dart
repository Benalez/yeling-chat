import 'dart:io';

import 'package:crypto/crypto.dart';

import '../models/server_profile.dart';

/// Build an [HttpClient] enforcing exact X.509 DER SHA-256 pinning when [expectedPin] is set.
HttpClient createPinnedHttpClient({
  required String expectedPin,
  String? allowedHost,
  Duration connectionTimeout = const Duration(seconds: 12),
}) {
  final pinNorm = normalizeTlsPin(expectedPin);
  final hostLower = allowedHost?.trim().toLowerCase() ?? '';
  final client = HttpClient()..connectionTimeout = connectionTimeout;

  if (pinNorm.isEmpty) {
    return client;
  }

  client.badCertificateCallback = (X509Certificate cert, String host, int port) {
    if (hostLower.isNotEmpty && host.toLowerCase() != hostLower) {
      return false;
    }
    final digest = sha256.convert(cert.der);
    final actualHex = digest.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join().toUpperCase();
    return actualHex == pinNorm;
  };
  return client;
}
