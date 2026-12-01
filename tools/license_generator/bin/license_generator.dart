import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';

String _argument(List<String> args, String name) {
  final index = args.indexOf(name);
  if (index < 0 || index + 1 >= args.length) {
    throw ArgumentError('Missing required argument: $name');
  }
  return args[index + 1];
}

DateTime _nextYear(DateTime start) =>
    DateTime.utc(start.year + 1, start.month, start.day, start.hour, start.minute, start.second, start.millisecond, start.microsecond);

String _base64Url(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

Future<void> main(List<String> args) async {
  if (args.contains('--help') || args.isEmpty) {
    stdout.writeln('''
NaeemSoft WMS — Owner License Generator

Required:
  --organization-id UUID
  --organization-name "Organization name"
  --country "Country name"
  --currency ISO-4217-CODE
  --activation-number 000..999 (000 first activation; increment after each 12-month renewal)
  --start-at ISO-8601 (optional; defaults to current UTC date and time)
  --private-key-file PATH

The private key file must contain the base64-encoded 32-byte Ed25519 seed.
Keep that file offline and never commit or send it to customers.
''');
    return;
  }

  final organizationId = _argument(args, '--organization-id');
  final organizationName = _argument(args, '--organization-name');
  final country = _argument(args, '--country');
  final currency = _argument(args, '--currency');
  final startAtIndex = args.indexOf('--start-at');
  final startDate = startAtIndex < 0
      ? DateTime.now().toUtc()
      : DateTime.parse(_argument(args, '--start-at')).toUtc();
  final activationNumber = int.parse(_argument(args, '--activation-number'));
  if (activationNumber < 0 || activationNumber > 999) {
    throw ArgumentError('--activation-number must be between 000 and 999.');
  }
  final activationCode = 'NaeemSoft-WMS ${activationNumber.toString().padLeft(3, '0')}';
  final privateKeyPath = _argument(args, '--private-key-file');
  final seedText = (await File(privateKeyPath).readAsString()).trim();
  final seed = base64Decode(seedText);
  if (seed.length != 32) {
    throw FormatException('The Ed25519 private seed must decode to exactly 32 bytes.');
  }

  final algorithm = Ed25519();
  final keyPair = await algorithm.newKeyPairFromSeed(seed);
  final publicKey = await keyPair.extractPublicKey();
  final expectedPublic = base64Decode('SVEukCxlrC3heQB63RA8Sywx6W2SUwBYZlNth5SZZ2E=');
  if (base64Encode(publicKey.bytes) != base64Encode(expectedPublic)) {
    throw StateError('Private key does not match the public key embedded in this WMS build.');
  }

  final expiresAt = _nextYear(startDate);
  final payload = <String, Object>{
    'version': 1,
    'activationCode': activationCode,
    'licenseId': DateTime.now().toUtc().microsecondsSinceEpoch.toString(),
    'organizationId': organizationId,
    'organizationName': organizationName,
    'country': country,
    'currency': currency,
    'issuedAtUtc': DateTime.now().toUtc().toIso8601String(),
    'startsAtUtc': startDate.toIso8601String(),
    'expiresAtUtc': expiresAt.toIso8601String(),
    'duration': '12_calendar_months',
  };
  final payloadEncoded = _base64Url(utf8.encode(jsonEncode(payload)));
  final signature = await algorithm.sign(
    utf8.encode(payloadEncoded),
    keyPair: keyPair,
  );
  final token = '$payloadEncoded.${_base64Url(signature.bytes)}';

  stdout.writeln('');
  stdout.writeln('LICENSE TOKEN — send this token to the organization:');
  stdout.writeln(token);
  stdout.writeln('');
  stdout.writeln('Activation code: $activationCode');
  stdout.writeln('Organization: $organizationName');
  stdout.writeln('Organization ID: $organizationId');
  stdout.writeln('Country / currency: $country / $currency');
  stdout.writeln('Starts (UTC): ${startDate.toIso8601String()}');
  stdout.writeln('Expires (UTC): ${expiresAt.toIso8601String()}');
  stdout.writeln('Do not share the private key or this generator with customers.');
}
