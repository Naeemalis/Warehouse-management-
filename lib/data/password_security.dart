import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as legacy_crypto;
import 'package:cryptography/cryptography.dart';

class PasswordCredential {
  const PasswordCredential({required this.hash, required this.salt});
  final String hash;
  final String salt;
}

/// Versioned password hashing with PBKDF2-HMAC-SHA-256.
/// Legacy SHA-256 credentials are verified once and upgraded at login.
class PasswordSecurity {
  PasswordSecurity._();

  static const int iterations = 600000;
  static const int _minimumAcceptedIterations = 100000;
  static const int _maximumAcceptedIterations = 1000000;
  static const int _saltLength = 16;
  static const int _keyBits = 256;

  static final Pbkdf2 _algorithm = Pbkdf2(
    macAlgorithm: Hmac.sha256(),
    iterations: iterations,
    bits: _keyBits,
  );

  static Future<PasswordCredential> create(String password) async {
    if (password.isEmpty) throw ArgumentError('Password cannot be empty');
    final random = Random.secure();
    final saltBytes = List<int>.generate(
      _saltLength, (_) => random.nextInt(256), growable: false,
    );
    final salt = base64Encode(saltBytes);
    final digest = await _derive(password, saltBytes, iterations);
    return PasswordCredential(
      salt: salt,
      hash: 'pbkdf2-sha256\$${iterations}\$${base64Encode(digest)}',
    );
  }

  static bool isLegacyHash(String storedHash) =>
      !storedHash.startsWith('pbkdf2-sha256\$');

  static Future<bool> verify({
    required String password,
    required String storedHash,
    required String storedSalt,
  }) async {
    if (password.isEmpty || storedHash.isEmpty || storedSalt.isEmpty) return false;

    if (isLegacyHash(storedHash)) {
      final legacy = legacy_crypto.sha256.convert(utf8.encode('$storedSalt:$password')).toString();
      return _constantTimeStringEquals(legacy, storedHash);
    }

    final parts = storedHash.split('\$');
    if (parts.length != 3 || parts[0] != 'pbkdf2-sha256') return false;
    final workFactor = int.tryParse(parts[1]);
    if (workFactor == null ||
        workFactor < _minimumAcceptedIterations ||
        workFactor > _maximumAcceptedIterations) {
      return false;
    }

    try {
      final saltBytes = base64Decode(storedSalt);
      final expected = base64Decode(parts[2]);
      if (saltBytes.length < _saltLength || expected.length != _keyBits ~/ 8) {
        return false;
      }
      final actual = await _derive(password, saltBytes, workFactor);
      return _constantTimeBytesEquals(actual, expected);
    } on FormatException {
      return false;
    }
  }

  static Future<List<int>> _derive(
    String password, List<int> salt, int workFactor,
  ) async {
    final algorithm = workFactor == iterations
        ? _algorithm
        : Pbkdf2(
            macAlgorithm: Hmac.sha256(),
            iterations: workFactor,
            bits: _keyBits,
          );
    final key = await algorithm.deriveKey(
      secretKey: SecretKey(utf8.encode(password)),
      nonce: salt,
    );
    return key.extractBytes();
  }

  static bool _constantTimeStringEquals(String a, String b) {
    if (a.length != b.length) return false;
    var difference = 0;
    for (var i = 0; i < a.length; i++) {
      difference |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return difference == 0;
  }

  static bool _constantTimeBytesEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var difference = 0;
    for (var i = 0; i < a.length; i++) {
      difference |= a[i] ^ b[i];
    }
    return difference == 0;
  }
}
