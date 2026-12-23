import 'package:flutter_test/flutter_test.dart';
import 'package:naeemsoft_wms/data/device_signaling_message.dart';

void main() {
  DeviceSignalingMessage message({
    DeviceSignalingMessageType type = DeviceSignalingMessageType.offer,
    String? description = 'v=0\\r\\n',
    String? candidate,
    String? sdpMid,
    int? sdpMLineIndex,
  }) {
    return DeviceSignalingMessage(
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
  }

  test('accepts a scoped SDP offer', () {
    expect(message().validate, returnsNormally);
  });

  test('rejects missing tenant scope', () {
    final invalid = DeviceSignalingMessage(
      type: DeviceSignalingMessageType.offer,
      tenantId: '',
      warehouseId: 'warehouse-a',
      sessionId: 'session-001',
      messageId: 'message-001',
      senderDeviceId: 'device-primary',
      recipientDeviceId: 'device-secondary',
      description: 'v=0',
    );
    expect(invalid.validate, throwsArgumentError);
  });

  test('rejects signaling to the same device', () {
    final invalid = DeviceSignalingMessage(
      type: DeviceSignalingMessageType.close,
      tenantId: 'tenant-a',
      warehouseId: 'warehouse-a',
      sessionId: 'session-001',
      messageId: 'message-001',
      senderDeviceId: 'device-primary',
      recipientDeviceId: 'device-primary',
    );
    expect(invalid.validate, throwsArgumentError);
  });

  test('accepts an ICE candidate', () {
    expect(
      message(
        type: DeviceSignalingMessageType.iceCandidate,
        description: null,
        candidate: 'candidate:1 1 UDP 1 192.0.2.1 5000 typ host',
        sdpMid: '0',
        sdpMLineIndex: 0,
      ).validate,
      returnsNormally,
    );
  });

  test('rejects an ICE candidate with a negative media line index', () {
    expect(
      message(
        type: DeviceSignalingMessageType.iceCandidate,
        description: null,
        candidate: 'candidate:1',
        sdpMLineIndex: -1,
      ).validate,
      throwsArgumentError,
    );
  });

  test('rejects oversized SDP descriptions', () {
    expect(
      message(
        description: 'x' * (DeviceSignalingMessage.maxDescriptionCharacters + 1),
      ).validate,
      throwsArgumentError,
    );
  });

  test('accepts a close message without negotiation fields', () {
    expect(
      message(
        type: DeviceSignalingMessageType.close,
        description: null,
      ).validate,
      returnsNormally,
    );
  });
}
