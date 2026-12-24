import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'device_enrollment_transcript.dart';

/// A device-bound Ed25519 identity.
///
/// The private key is persisted only in platform secure storage. It is never
/// returned by this API, written to SQLite, or included in pairing payloads.
class DeviceIdentity {
  DeviceIdentity._(this._keyPair, this.publicKeyBytes);

  static const FlutterSecureStorage _storage = FlutterSecureStorage();
  static const String _privateKeyStorageKey = 'wms_device_ed25519_private_v1';
  static const String _publicKeyStorageKey = 'wms_device_ed25519_public_v1';
  static const String _domain = 'NaeemSoft-WMS/device-auth/v1:';
  static final Ed25519 _algorithm = Ed25519();

  final SimpleKeyPair _keyPair;
  final List<int> publicKeyBytes;

  String get deviceId => sha256.convert(publicKeyBytes).toString();
  String get publicKeyBase64 => base64Encode(publicKeyBytes);
  String get publicKeyFingerprint => sha256.convert(publicKeyBytes).toString();

  /// Loads the existing device key or creates a new identity on first use.
  static Future<DeviceIdentity> loadOrCreate() async {
    final privateValue = await _storage.read(key: _privateKeyStorageKey);
    final publicValue = await _storage.read(key: _publicKeyStorageKey);

    if (privateValue != null && publicValue != null) {
      try {
        final privateBytes = base64Decode(privateValue);
        final publicBytes = base64Decode(publicValue);
        if (privateBytes.length != 32 || publicBytes.length != 32) {
          throw const FormatException('Invalid Ed25519 key length');
        }
        final pair = SimpleKeyPairData(
          privateBytes,
          publicKey: SimplePublicKey(publicBytes, type: KeyPairType.ed25519),
          type: KeyPairType.ed25519,
        );
        return DeviceIdentity._(pair, List<int>.unmodifiable(publicBytes));
      } on FormatException {
        await _storage.delete(key: _privateKeyStorageKey);
        await _storage.delete(key: _publicKeyStorageKey);
      }
    } else if (privateValue != null || publicValue != null) {
      await _storage.delete(key: _privateKeyStorageKey);
      await _storage.delete(key: _publicKeyStorageKey);
    }

    final pair = await _algorithm.newKeyPair();
    final privateBytes = await pair.extractPrivateKeyBytes();
    final publicBytes = (await pair.extractPublicKey()).bytes;
    await _storage.write(
      key: _privateKeyStorageKey,
      value: base64Encode(privateBytes),
    );
    await _storage.write(
      key: _publicKeyStorageKey,
      value: base64Encode(publicBytes),
    );
    return DeviceIdentity._(pair, List<int>.unmodifiable(publicBytes));
  }

  /// Signs a fresh server challenge with domain separation.
  /// Challenges shorter than 32 bytes are rejected.
  Future<String> signChallenge(List<int> challenge) async {
    if (challenge.length < 32 || challenge.length > 256) {
      throw ArgumentError('Challenge must contain 32 to 256 bytes');
    }
    final message = <int>[...utf8.encode(_domain), ...challenge];
    final signature = await _algorithm.sign(message, keyPair: _keyPair);
    return base64Encode(signature.bytes);
  }


  /// Signs the complete canonical enrollment transcript (protocol v1).
  ///
  /// Unlike the legacy challenge helper, the transcript already includes its
  /// domain separator and every enrollment binding field.
  Future<String> signEnrollmentTranscript(
    DeviceEnrollmentTranscript transcript,
  ) async {
    final signature = await _algorithm.sign(
      transcript.encode(),
      keyPair: _keyPair,
    );
    return base64Encode(signature.bytes);
  }

  /// Verifies an enrollment signature over the exact canonical transcript.
  static Future<bool> verifyEnrollmentTranscript({
    required DeviceEnrollmentTranscript transcript,
    required String signatureBase64,
    required List<int> publicKey,
  }) async {
    if (publicKey.length != 32) return false;
    try {
      final signatureBytes = base64Decode(signatureBase64);
      if (signatureBytes.length != 64) return false;
      return await _algorithm.verify(
        transcript.encode(),
        signature: Signature(
          signatureBytes,
          publicKey: SimplePublicKey(publicKey, type: KeyPairType.ed25519),
        ),
      );
    } on FormatException {
      return false;
    } on ArgumentError {
      return false;
    }
  }

  /// Verifies a challenge signature using an enrolled public key.
  static Future<bool> verifyChallenge({
    required List<int> challenge,
    required String signatureBase64,
    required List<int> publicKey,
  }) async {
    if (challenge.length < 32 ||
        challenge.length > 256 ||
        publicKey.length != 32) {
      return false;
    }
    try {
      final signatureBytes = base64Decode(signatureBase64);
      if (signatureBytes.length != 64) return false;
      final message = <int>[...utf8.encode(_domain), ...challenge];
      return await _algorithm.verify(
        message,
        signature: Signature(
          signatureBytes,
          publicKey: SimplePublicKey(publicKey, type: KeyPairType.ed25519),
        ),
      );
    } on FormatException {
      return false;
    }
  }
}
