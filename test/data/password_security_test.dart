import 'dart:convert';

import 'package:crypto/crypto.dart' as legacy_crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:naeemsoft_wms/data/password_security.dart';

void main() {
  group('PasswordSecurity', () {
    test('creates a salted PBKDF2 credential and verifies it', () async {
      final credential = await PasswordSecurity.create('Correct horse battery');
      expect(credential.hash, startsWith('pbkdf2-sha256\$600000\$'));
      expect(credential.salt, isNotEmpty);
      expect(await PasswordSecurity.verify(
        password: 'Correct horse battery',
        storedHash: credential.hash,
        storedSalt: credential.salt,
      ), isTrue);
    });

    test('uses a fresh salt for every credential', () async {
      final first = await PasswordSecurity.create('same password');
      final second = await PasswordSecurity.create('same password');
      expect(first.salt, isNot(second.salt));
      expect(first.hash, isNot(second.hash));
    });

    test('rejects an incorrect password and malformed credentials', () async {
      final credential = await PasswordSecurity.create('Correct horse battery');
      expect(await PasswordSecurity.verify(
        password: 'incorrect password',
        storedHash: credential.hash,
        storedSalt: credential.salt,
      ), isFalse);
      expect(await PasswordSecurity.verify(
        password: 'Correct horse battery',
        storedHash: 'pbkdf2-sha256\$1\${base64Encode(List<int>.filled(32, 0))}',
        storedSalt: credential.salt,
      ), isFalse);
    });

    test('recognizes and verifies existing legacy SHA-256 credentials', () async {
      const salt = 'legacy-salt';
      const password = 'Old password';
      final hash = legacy_crypto.sha256.convert(utf8.encode('$salt:$password')).toString();
      expect(PasswordSecurity.isLegacyHash(hash), isTrue);
      expect(await PasswordSecurity.verify(
        password: password, storedHash: hash, storedSalt: salt,
      ), isTrue);
      expect(await PasswordSecurity.verify(
        password: 'wrong', storedHash: hash, storedSalt: salt,
      ), isFalse);
    });
  });
}
