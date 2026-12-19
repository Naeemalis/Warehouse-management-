import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naeemsoft_wms/data/device_identity.dart';

void main() {
  group('DeviceIdentity challenge signatures', () {
    const algorithm = Ed25519();
    const domain = 'NaeemSoft-WMS/device-auth/v1:';

    test('accepts a valid Ed25519 challenge signature', () async {
      final keyPair = await algorithm.newKeyPair();
      final publicKey = (await keyPair.extractPublicKey()).bytes;
      final challenge = List<int>.generate(32, (index) => index + 1);
      final signature = await algorithm.sign(
        <int>[...utf8.encode(domain), ...challenge],
        keyPair: keyPair,
      );

      expect(
        await DeviceIdentity.verifyChallenge(
          challenge: challenge,
          signatureBase64: base64Encode(signature.bytes),
          publicKey: publicKey,
        ),
        isTrue,
      );
    });

    test('rejects a signature made for a different challenge', () async {
      final keyPair = await algorithm.newKeyPair();
      final publicKey = (await keyPair.extractPublicKey()).bytes;
      final challenge = List<int>.filled(32, 7);
      final signature = await algorithm.sign(
        <int>[...utf8.encode(domain), ...challenge],
        keyPair: keyPair,
      );

      expect(
        await DeviceIdentity.verifyChallenge(
          challenge: List<int>.filled(32, 8),
          signatureBase64: base64Encode(signature.bytes),
          publicKey: publicKey,
        ),
        isFalse,
      );
    });

    test('rejects malformed challenge, key and signature input', () async {
      expect(
        await DeviceIdentity.verifyChallenge(
          challenge: List<int>.filled(12, 1),
          signatureBase64: 'not-base64',
          publicKey: List<int>.filled(32, 1),
        ),
        isFalse,
      );
      expect(
        await DeviceIdentity.verifyChallenge(
          challenge: List<int>.filled(32, 1),
          signatureBase64: 'not-base64',
          publicKey: List<int>.filled(12, 1),
        ),
        isFalse,
      );
    });
  });
}
