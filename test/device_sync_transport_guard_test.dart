import 'package:flutter_test/flutter_test.dart';
import 'package:naeemsoft_wms/data/device_tls_fingerprint.dart';

void main() {
  group('DeviceTlsFingerprint', () {
    const sha256Abc =
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';

    test('computes SHA-256 from PEM certificate DER', () {
      const pem = '''
-----BEGIN CERTIFICATE-----
YWJj
-----END CERTIFICATE-----
''';
      expect(DeviceTlsFingerprint.fromCertificatePem(pem), sha256Abc);
    });

    test('normalizes colon-delimited SHA-256 fingerprints', () {
      expect(
        DeviceTlsFingerprint.normalize(
          'BA:78:16:BF:8F:01:CF:EA:41:41:40:DE:5D:AE:22:23:'
          'B0:03:61:A3:96:17:7A:9C:B4:10:FF:61:F2:00:15:AD',
        ),
        sha256Abc,
      );
    });

    test('matches the exact presented certificate DER', () {
      expect(
        DeviceTlsFingerprint.matchesDer('abc'.codeUnits, sha256Abc),
        isTrue,
      );
      expect(
        DeviceTlsFingerprint.matchesDer('abd'.codeUnits, sha256Abc),
        isFalse,
      );
    });

    test('rejects malformed certificate and fingerprint data', () {
      expect(
        () => DeviceTlsFingerprint.fromCertificatePem('not a certificate'),
        throwsFormatException,
      );
      expect(
        () => DeviceTlsFingerprint.normalize('1234'),
        throwsFormatException,
      );
    });
  });
}
