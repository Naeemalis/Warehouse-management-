import 'dart:async';
import 'dart:typed_data';

/// Network path currently carrying a peer connection.
///
/// A direct path is preferred, but a TURN relay is a normal fallback when
/// carrier NATs or firewalls prevent direct connectivity.
enum DeviceTransportPath {
  unknown,
  localNetwork,
  directPeer,
  relay,
}

/// Lifecycle state of a transport session.
enum DeviceTransportState {
  disconnected,
  connecting,
  connected,
  reconnecting,
  failed,
}

/// Public identity and routing scope for an already-enrolled peer.
///
/// These values are routing claims, not proof of identity. A concrete
/// transport must authenticate the peer and verify the tenant/warehouse
/// binding before it exposes the session as connected.
class DeviceTransportPeer {
  const DeviceTransportPeer({
    required this.tenantId,
    required this.warehouseId,
    required this.deviceId,
  });

  final String tenantId;
  final String warehouseId;
  final String deviceId;

  void validate() {
    if (tenantId.trim().isEmpty ||
        warehouseId.trim().isEmpty ||
        deviceId.trim().isEmpty) {
      throw ArgumentError('Tenant, warehouse, and device IDs are required.');
    }
  }
}

/// A versioned transport packet.
///
/// Business payloads must already be authenticated/encrypted by the
/// application protocol before being passed to a transport implementation.
/// The transport must enforce its own maximum frame size as well.
class DeviceTransportPacket {
  DeviceTransportPacket({
    required this.protocolVersion,
    required this.tenantId,
    required this.warehouseId,
    required this.messageId,
    required this.senderDeviceId,
    required this.recipientDeviceId,
    required Uint8List payload,
  }) : payload = Uint8List.fromList(payload);

  static const int currentProtocolVersion = 1;
  static const int maxPayloadBytes = 1024 * 1024;

  final int protocolVersion;
  final String tenantId;
  final String warehouseId;
  final String messageId;
  final String senderDeviceId;
  final String recipientDeviceId;
  final Uint8List payload;

  void validate() {
    if (protocolVersion != currentProtocolVersion) {
      throw ArgumentError.value(
        protocolVersion,
        'protocolVersion',
        'Unsupported transport protocol version.',
      );
    }
    if (tenantId.trim().isEmpty ||
        warehouseId.trim().isEmpty ||
        messageId.trim().isEmpty ||
        senderDeviceId.trim().isEmpty ||
        recipientDeviceId.trim().isEmpty) {
      throw ArgumentError('Packet routing and identity fields are required.');
    }
    if (payload.isEmpty || payload.length > maxPayloadBytes) {
      throw ArgumentError.value(
        payload.length,
        'payload',
        'Packet payload must be between 1 byte and $maxPayloadBytes bytes.',
      );
    }
  }
}

/// Stable interface between WMS synchronization and network technologies.
///
/// Implementations may use the existing local HTTPS gateway or WebRTC
/// DataChannels. This abstraction deliberately contains no SQLite access,
/// invoice logic, stock logic, or authority-election behavior.
abstract interface class DeviceTransport {
  Stream<DeviceTransportState> get stateChanges;

  Stream<DeviceTransportPacket> get incomingPackets;

  DeviceTransportState get state;

  DeviceTransportPath get activePath;

  Future<void> connect(DeviceTransportPeer peer);

  Future<void> send(DeviceTransportPacket packet);

  Future<void> close();
}

/// Creates the selected transport without coupling callers to an implementation.
abstract interface class DeviceTransportFactory {
  DeviceTransport create();
}
