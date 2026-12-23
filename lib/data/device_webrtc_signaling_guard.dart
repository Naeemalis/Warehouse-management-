import 'device_signaling_message.dart';
import 'device_webrtc_session_context.dart';

/// Validates inbound signaling against one authenticated peer session.
///
/// This is a client-side routing/replay guard, not a substitute for server-side
/// authentication or cryptographic peer authentication. A full guard refuses
/// additional messages rather than evicting old IDs, so a replay cannot become
/// acceptable again during the same session.
class DeviceWebRtcSignalingGuard {
  DeviceWebRtcSignalingGuard({
    required this.context,
    this.maxSeenMessageIds = 4096,
  }) {
    context.validate();
    if (maxSeenMessageIds <= 0) {
      throw ArgumentError.value(
        maxSeenMessageIds,
        'maxSeenMessageIds',
        'Must be greater than zero.',
      );
    }
  }

  final DeviceWebRtcSessionContext context;
  final int maxSeenMessageIds;
  final Set<String> _seenMessageIds = <String>{};

  int get seenMessageCount => _seenMessageIds.length;

  /// Validates and records one inbound message ID.
  ///
  /// Offer/answer direction is role-specific. ICE and close messages are
  /// accepted from the enrolled peer in either role. The caller must still
  /// enforce SDP state transitions and authenticate the peer cryptographically
  /// before exposing a data channel to application traffic.
  void validateAndAccept(DeviceSignalingMessage message) {
    message.validate();

    if (message.tenantId != context.tenantId ||
        message.warehouseId != context.warehouseId ||
        message.sessionId != context.sessionId ||
        message.senderDeviceId != context.peer.deviceId ||
        message.recipientDeviceId != context.localDeviceId) {
      throw ArgumentError('Inbound signaling does not match this peer session.');
    }

    final expectedSdpType = context.role == DeviceWebRtcRole.offerer
        ? DeviceSignalingMessageType.answer
        : DeviceSignalingMessageType.offer;
    if ((message.type == DeviceSignalingMessageType.offer ||
            message.type == DeviceSignalingMessageType.answer) &&
        message.type != expectedSdpType) {
      throw ArgumentError('Unexpected SDP message for this WebRTC role.');
    }

    if (_seenMessageIds.contains(message.messageId)) {
      throw StateError('Duplicate signaling message ID.');
    }
    if (_seenMessageIds.length >= maxSeenMessageIds) {
      throw StateError(
        'Signaling replay window is full; establish a new session.',
      );
    }

    _seenMessageIds.add(message.messageId);
  }

  void clear() => _seenMessageIds.clear();
}
