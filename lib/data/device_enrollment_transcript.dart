import 'dart:convert';
import 'dart:typed_data';

/// Canonical cross-platform bytes signed during device enrollment.
///
/// Encoding v1:
/// domain || uint16(version) || 32-byte challenge || five uint16-length-prefixed
/// UTF-8 fields || uint64(expiry Unix seconds). All integers are big-endian.
class DeviceEnrollmentTranscript {
  DeviceEnrollmentTranscript({
    required this.challenge,
    required this.tenantId,
    required this.warehouseId,
    required this.deviceId,
    required this.keyFingerprint,
    required this.invitationId,
    required this.expiresAtUnixSeconds,
  });

  static const int protocolVersion = 1;
  static const List<int> _domain = [
    0x4e, 0x61, 0x65, 0x65, 0x6d, 0x53, 0x6f, 0x66, 0x74, 0x2d,
    0x57, 0x4d, 0x53, 0x2f, 0x64, 0x65, 0x76, 0x69, 0x63, 0x65,
    0x2d, 0x65, 0x6e, 0x72, 0x6f, 0x6c, 0x6c, 0x6d, 0x65, 0x6e,
    0x74, 0x2f, 0x76, 0x31, 0x00,
  ];

  final List<int> challenge;
  final String tenantId;
  final String warehouseId;
  final String deviceId;
  final String keyFingerprint;
  final String invitationId;
  final int expiresAtUnixSeconds;

  Uint8List encode() {
    if (challenge.length != 32) {
      throw ArgumentError('Enrollment challenge must contain exactly 32 bytes');
    }
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(keyFingerprint)) {
      throw ArgumentError('Key fingerprint must be 64 lowercase hexadecimal characters');
    }
    if (expiresAtUnixSeconds < 1) {
      throw ArgumentError('Enrollment expiry must be a positive Unix timestamp');
    }

    final fields = [
      tenantId, warehouseId, deviceId, keyFingerprint, invitationId,
    ];
    final encodedFields = <List<int>>[];
    for (final field in fields) {
      if (field.isEmpty) throw ArgumentError('Enrollment transcript fields cannot be empty');
      final bytes = utf8.encode(field);
      if (bytes.length > 256) {
        throw ArgumentError('Enrollment transcript field exceeds 256 UTF-8 bytes');
      }
      encodedFields.add(bytes);
    }

    final builder = BytesBuilder(copy: false)
      ..add(_domain)
      ..add(_uint16(protocolVersion))
      ..add(challenge);
    for (final field in encodedFields) {
      builder
        ..add(_uint16(field.length))
        ..add(field);
    }
    builder.add(_uint64(expiresAtUnixSeconds));
    return builder.takeBytes();
  }

  static List<int> _uint16(int value) => [
    (value >> 8) & 0xff,
    value & 0xff,
  ];

  static List<int> _uint64(int value) {
    var remaining = value;
    final bytes = List<int>.filled(8, 0);
    for (var index = 7; index >= 0; index--) {
      bytes[index] = remaining & 0xff;
      remaining = remaining ~/ 256;
    }
    if (remaining != 0) throw ArgumentError('Enrollment expiry exceeds uint64');
    return bytes;
  }
}
