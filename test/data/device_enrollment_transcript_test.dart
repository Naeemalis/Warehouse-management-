import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:naeemsoft_wms/data/device_enrollment_transcript.dart';

void main() {
  DeviceEnrollmentTranscript fixture() => DeviceEnrollmentTranscript(
    challenge: List<int>.generate(32, (index) => index),
    tenantId: 'tenant-001',
    warehouseId: 'warehouse-001',
    deviceId: 'device-001',
    keyFingerprint: 'a' * 64,
    invitationId: 'invite-001',
    expiresAtUnixSeconds: 1893456000,
  );

  test('matches the Node.js enrollment transcript v1 test vector', () {
    const expectedHex = '4e6165656d536f66742d574d532f6465766963652d656e726f6c6c6d656e742f7631000001000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f000a74656e616e742d303031000d77617265686f7573652d303031000a6465766963652d303031004061616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161000a696e766974652d3030310000000070dbd880';
    final actual = fixture().encode().map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
    expect(actual, expectedHex);
  });

  test('rejects a challenge that is not exactly 32 bytes', () {
    expect(
      () => DeviceEnrollmentTranscript(
        challenge: List<int>.filled(31, 1),
        tenantId: 'tenant-001',
        warehouseId: 'warehouse-001',
        deviceId: 'device-001',
        keyFingerprint: 'a' * 64,
        invitationId: 'invite-001',
        expiresAtUnixSeconds: 1893456000,
      ).encode(),
      throwsArgumentError,
    );
  });

  test('rejects malformed key fingerprints and empty fields', () {
    expect(
      () => DeviceEnrollmentTranscript(
        challenge: List<int>.filled(32, 1),
        tenantId: 'tenant-001',
        warehouseId: 'warehouse-001',
        deviceId: 'device-001',
        keyFingerprint: 'not-a-fingerprint',
        invitationId: 'invite-001',
        expiresAtUnixSeconds: 1893456000,
      ).encode(),
      throwsArgumentError,
    );
    expect(
      () => DeviceEnrollmentTranscript(
        challenge: List<int>.filled(32, 1),
        tenantId: '',
        warehouseId: 'warehouse-001',
        deviceId: 'device-001',
        keyFingerprint: 'a' * 64,
        invitationId: 'invite-001',
        expiresAtUnixSeconds: 1893456000,
      ).encode(),
      throwsArgumentError,
    );
  });
}
