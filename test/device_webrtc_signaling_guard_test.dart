import 'package:flutter_test/flutter_test.dart';
import 'package:naeemsoft_wms/data/device_signaling_message.dart';
import 'package:naeemsoft_wms/data/device_transport.dart';
import 'package:naeemsoft_wms/data/device_webrtc_session_context.dart';
import 'package:naeemsoft_wms/data/device_webrtc_signaling_guard.dart';

void main() {
  DeviceWebRtcSessionContext context({
    DeviceWebRtcRole role = DeviceWebRtcRole.offerer,
  }) =>
      DeviceWebRtcSessionContext(
        sessionId: 'session-1',
        tenantId: 'tenant-1',
        warehouseId: 'warehouse-1',
        localDeviceId: 'device-local',
        peer: const DeviceTransportPeer(
          tenantId: 'tenant-1',
          warehouseId: 'warehouse-1',
          deviceId: 'device-peer',
        ),
        role: role,
      );

  DeviceSignalingMessage message({
    DeviceSignalingMessageType type = DeviceSignalingMessageType.answer,
    String messageId = 'message-1',
    String tenantId = 'tenant-1',
    String warehouseId = 'warehouse-1',
    String sessionId = 'session-1',
    String sender = 'device-peer',
    String recipient = 'device-local',
  }) =>
      DeviceSignalingMessage(
        type: type,
        tenantId: tenantId,
        warehouseId: warehouseId,
        sessionId: sessionId,
        messageId: messageId,
        senderDeviceId: sender,
        recipientDeviceId: recipient,
        description: type == DeviceSignalingMessageType.offer ||
                type == DeviceSignalingMessageType.answer
            ? 'v=0'
            : null,
        candidate: type == DeviceSignalingMessageType.iceCandidate
            ? 'candidate:1'
            : null,
      );

  test('accepts an answer for the offerer role', () {
    final guard = DeviceWebRtcSignalingGuard(context: context());
    expect(() => guard.validateAndAccept(message()), returnsNormally);
    expect(guard.seenMessageCount, 1);
  });

  test('accepts an offer for the answerer role', () {
    final guard = DeviceWebRtcSignalingGuard(
      context: context(role: DeviceWebRtcRole.answerer),
    );
    expect(
      () => guard.validateAndAccept(
        message(type: DeviceSignalingMessageType.offer),
      ),
      returnsNormally,
    );
  });

  test('rejects offer delivered to offerer', () {
    final guard = DeviceWebRtcSignalingGuard(context: context());
    expect(
      () => guard.validateAndAccept(
        message(type: DeviceSignalingMessageType.offer),
      ),
      throwsArgumentError,
    );
  });

  test('rejects tenant, warehouse, session, sender, or recipient mismatch', () {
    final guard = DeviceWebRtcSignalingGuard(context: context());
    final invalidMessages = [
      message(tenantId: 'other-tenant'),
      message(warehouseId: 'other-warehouse'),
      message(sessionId: 'other-session'),
      message(sender: 'untrusted-device'),
      message(recipient: 'another-device'),
    ];

    for (final invalid in invalidMessages) {
      expect(() => guard.validateAndAccept(invalid), throwsArgumentError);
    }
    expect(guard.seenMessageCount, 0);
  });

  test('rejects duplicate message IDs', () {
    final guard = DeviceWebRtcSignalingGuard(context: context());
    guard.validateAndAccept(message());
    expect(() => guard.validateAndAccept(message()), throwsStateError);
    expect(guard.seenMessageCount, 1);
  });

  test('fails closed when replay window is full', () {
    final guard = DeviceWebRtcSignalingGuard(
      context: context(),
      maxSeenMessageIds: 1,
    );
    guard.validateAndAccept(message());
    expect(
      () => guard.validateAndAccept(message(messageId: 'message-2')),
      throwsStateError,
    );
    expect(guard.seenMessageCount, 1);
  });

  test('accepts ICE and close from the enrolled peer', () {
    final guard = DeviceWebRtcSignalingGuard(context: context());
    expect(
      () => guard.validateAndAccept(
        message(type: DeviceSignalingMessageType.iceCandidate),
      ),
      returnsNormally,
    );
    expect(
      () => guard.validateAndAccept(
        message(type: DeviceSignalingMessageType.close, messageId: 'close-1'),
      ),
      returnsNormally,
    );
  });

  test('clear resets replay tracking for disposal', () {
    final guard = DeviceWebRtcSignalingGuard(context: context());
    guard.validateAndAccept(message());
    guard.clear();
    expect(guard.seenMessageCount, 0);
  });
}
