import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Utilities for bootstrapping trust in a self-signed local-network TLS host.
/// The expected fingerprint is obtained from the host's QR invitation.
class DeviceTlsFingerprint {
  DeviceTlsFingerprint._();

  static String fromCertificatePem(String certificatePem) {
    const begin = '-----BEGIN CERTIFICATE-----';
    const end = '-----END CERTIFICATE-----';
    final start = certificatePem.indexOf(begin);
    final finish = certificatePem.indexOf(end);
    if (start < 0 || finish <= start) {
      throw const FormatException('A PEM X.509 certificate is required');
    }
    final encoded = certificatePem
        .substring(start + begin.length, finish)
        .replaceAll(RegExp(r'\\s+'), '');
    final der = base64Decode(encoded);
    if (der.isEmpty) {
      throw const FormatException('The certificate is empty');
    }
    return sha256.convert(der).toString();
  }

  static String normalize(String fingerprint) {
    final value = fingerprint
        .replaceAll(':', '')
        .replaceAll(RegExp(r'\\s+'), '')
        .toLowerCase();
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(value)) {
      throw const FormatException('Certificate SHA-256 fingerprint must be 64 hexadecimal characters');
    }
    return value;
  }

  static bool matchesDer(List<int> certificateDer, String expectedFingerprint) {
    final expected = normalize(expectedFingerprint);
    final actual = sha256.convert(certificateDer).toString();
    if (actual.length != expected.length) return false;
    var difference = 0;
    for (var i = 0; i < actual.length; i++) {
      difference |= actual.codeUnitAt(i) ^ expected.codeUnitAt(i);
    }
    return difference == 0;
  }
}
