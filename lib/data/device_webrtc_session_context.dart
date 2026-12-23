import 'device_transport.dart';

/// The role assigned to a device by the trusted pairing/session coordinator.
///
/// Do not infer this role from device IDs or connection timing. The role must
/// be part of the authenticated session invitation accepted by both peers.
enum DeviceWebRtcRole {
  offerer,
  answerer,
}

/// Immutable, tenant-scoped context for one negotiated peer session.
///
/// [sessionId] must be a fresh, unpredictable identifier created by the
/// trusted pairing/session coordinator and shared with both enrolled peers.
/// This value is not itself proof of authorization; peer authentication and
/// signed session binding are still required before application data flows.
class DeviceWebRtcSessionContext {
  const DeviceWebRtcSessionContext({
    required this.sessionId,
    required this.tenantId,
    required this.warehouseId,
    required this.localDeviceId,
    required this.peer,
    required this.role,
  });

  static const int maxIdentifierCharacters = 256;

  final String sessionId;
  final String tenantId;
  final String warehouseId;
  final String localDeviceId;
  final DeviceTransportPeer peer;
  final DeviceWebRtcRole role;

  /// Validates routing consistency before creating a peer connection.
  ///
  /// This is a local consistency check, not cryptographic authentication.
  void validate() {
    final identifiers = <String>[
      sessionId,
      tenantId,
      warehouseId,
      localDeviceId,
      peer.deviceId,
    ];
    if (identifiers.any((value) =>
        value.trim().isEmpty || value.length > maxIdentifierCharacters)) {
      throw ArgumentError('WebRTC session identifiers are required.');
    }

    peer.validate();
    if (peer.tenantId != tenantId || peer.warehouseId != warehouseId) {
      throw ArgumentError('Peer tenant and warehouse must match the session.');
    }
    if (peer.deviceId == localDeviceId) {
      throw ArgumentError('A device cannot establish a session with itself.');
    }
  }
}
