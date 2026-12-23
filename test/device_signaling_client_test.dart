import 'package:flutter_test/flutter_test.dart';
import 'package:naeemsoft_wms/data/device_signaling_client.dart';
import 'package:naeemsoft_wms/data/device_signaling_message.dart';

void main() {
  DeviceSignalingConnectionConfig config({
    Uri? endpoint,
    String tenantId = 'tenant-a',
    String warehouseId = 'warehouse-a',
    String deviceId = 'device-primary',
    String authorizationToken = 'short-lived-test-token',
  }) {
    return DeviceSignalingConnectionConfig(
      endpoint: endpoint ?? Uri.parse('wss://signaling.example.test/v1'),
      tenantId: tenantId,
      warehouseId: warehouseId,
      deviceId: deviceId,
      authorizationToken: authorizationToken,
    );
  }

  DeviceSignalingMessage offer({
    String tenantId = 'tenant-a',
    String warehouseId = 'warehouse-a',
    String senderDeviceId = 'device-primary',
  }) {
    return DeviceSignalingMessage(
      type: DeviceSignalingMessageType.offer,
      tenantId: tenantId,
      warehouseId: warehouseId,
      sessionId: 'session-001',
      messageId: 'message-001',
      senderDeviceId: senderDeviceId,
      recipientDeviceId: 'device-secondary',
      description: 'v=0',
    );
  }

  test('accepts a secure signaling endpoint and complete identity scope', () {
    expect(config().validate, returnsNormally);
  });

  test('rejects an insecure signaling endpoint', () {
    expect(
      config(endpoint: Uri.parse('ws://signaling.example.test')).validate,
      throwsArgumentError,
    );
  });

  test('rejects credentials embedded in the endpoint URI', () {
    expect(
      config(
        endpoint: Uri.parse('wss://user:password@signaling.example.test'),
      ).validate,
      throwsArgumentError,
    );
  });

  test('rejects missing tenant identity', () {
    expect(config(tenantId: ' ').validate, throwsArgumentError);
  });

  test('rejects a missing short-lived authorization token', () {
    expect(config(authorizationToken: '').validate, throwsArgumentError);
  });

  test('accepts an outbound envelope matching the authenticated device', () {
    expect(() => config().validateOutbound(offer()), returnsNormally);
  });

  test('rejects an outbound envelope for another tenant', () {
    expect(
      () => config().validateOutbound(offer(tenantId: 'tenant-b')),
      throwsArgumentError,
    );
  });

  test('rejects an outbound envelope for another warehouse', () {
    expect(
      () => config().validateOutbound(offer(warehouseId: 'warehouse-b')),
      throwsArgumentError,
    );
  });

  test('rejects an outbound envelope claiming another sender device', () {
    expect(
      () => config().validateOutbound(
        offer(senderDeviceId: 'device-unenrolled'),
      ),
      throwsArgumentError,
    );
  });

  test('redacts the authorization token from diagnostic text', () {
    final value = config(authorizationToken: 'do-not-print-this-token');
    expect(value.toString(), isNot(contains('do-not-print-this-token')));
    expect(value.toString(), contains('[REDACTED]'));
  });
}
