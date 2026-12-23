import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:naeemsoft_wms/data/device_signaling_message.dart';
import 'package:naeemsoft_wms/data/device_signaling_wire_codec.dart';

void main() {
  const codec = DeviceSignalingWireCodec();

  DeviceSignalingMessage message({
    DeviceSignalingMessageType type = DeviceSignalingMessageType.offer,
    String? description = 'v=0\\r\\n',
    String? candidate,
    String? sdpMid,
    int? sdpMLineIndex,
  }) => DeviceSignalingMessage(
    type: type,
    tenantId: 'tenant-a',
    warehouseId: 'warehouse-a',
    sessionId: 'session-001',
    messageId: 'message-001',
    senderDeviceId: 'device-primary',
    recipientDeviceId: 'device-secondary',
    description: description,
    candidate: candidate,
    sdpMid: sdpMid,
    sdpMLineIndex: sdpMLineIndex,
  );

  test('round-trips a versioned SDP offer', () {
    final original = message();
    final encoded = codec.encode(original);
    final decoded = codec.decode(encoded);
    expect(jsonDecode(encoded)['version'], 1);
    expect(decoded.type, original.type);
    expect(decoded.tenantId, original.tenantId);
    expect(decoded.warehouseId, original.warehouseId);
    expect(decoded.sessionId, original.sessionId);
    expect(decoded.messageId, original.messageId);
    expect(decoded.senderDeviceId, original.senderDeviceId);
    expect(decoded.recipientDeviceId, original.recipientDeviceId);
    expect(decoded.description, original.description);
  });

  test('round-trips ICE candidate metadata', () {
    final original = message(
      type: DeviceSignalingMessageType.iceCandidate,
      description: null,
      candidate: 'candidate:1 1 UDP 1 192.0.2.1 5000 typ host',
      sdpMid: '0',
      sdpMLineIndex: 0,
    );
    final decoded = codec.decode(codec.encode(original));
    expect(decoded.type, DeviceSignalingMessageType.iceCandidate);
    expect(decoded.candidate, original.candidate);
    expect(decoded.sdpMid, '0');
    expect(decoded.sdpMLineIndex, 0);
  });

  test('round-trips close messages', () {
    final decoded = codec.decode(codec.encode(message(
      type: DeviceSignalingMessageType.close,
      description: null,
    )));
    expect(decoded.type, DeviceSignalingMessageType.close);
    expect(decoded.description, isNull);
    expect(decoded.candidate, isNull);
  });

  test('rejects unsupported protocol versions', () {
    final encoded = codec.encode(message()).replaceAll('"version":1', '"version":2');
    expect(() => codec.decode(encoded), throwsFormatException);
  });

  test('rejects unknown message types', () {
    final encoded = codec.encode(message()).replaceAll('"type":"offer"', '"type":"payload"');
    expect(() => codec.decode(encoded), throwsFormatException);
  });

  test('rejects unknown envelope fields', () {
    final encoded = codec.encode(message()).replaceAll(
      '"version":1',
      '"version":1,"warehouse_payload":{"stock":10}',
    );
    expect(() => codec.decode(encoded), throwsFormatException);
  });

  test('rejects fields with the wrong JSON type', () {
    final encoded = codec.encode(message()).replaceAll(
      '"tenant_id":"tenant-a"',
      '"tenant_id":42',
    );
    expect(() => codec.decode(encoded), throwsFormatException);
  });

  test('rejects malformed and non-object JSON', () {
    expect(() => codec.decode('{broken'), throwsFormatException);
    expect(() => codec.decode('[]'), throwsFormatException);
  });

  test('rejects oversized wire messages', () {
    expect(
      () => codec.decode(' ' * (DeviceSignalingWireCodec.maxWireBytes + 1)),
      throwsFormatException,
    );
  });

  test('omits null optional fields from encoded messages', () {
    final encoded = codec.encode(message(
      type: DeviceSignalingMessageType.close,
      description: null,
    ));
    expect(encoded, isNot(contains('description')));
    expect(encoded, isNot(contains('candidate')));
  });
}
