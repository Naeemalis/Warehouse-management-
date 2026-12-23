import 'dart:async';

import 'device_signaling_message.dart';

/// Lifecycle of the signaling control-plane connection.
enum DeviceSignalingState {
  disconnected,
  connecting,
  connected,
  reconnecting,
  failed,
}

/// Short-lived credentials and tenant scope for one signaling connection.
///
/// The authorization token must be issued by the trusted authentication
/// service, must be short-lived, and must never be persisted or logged.
/// The signaling server remains responsible for checking that the authenticated
/// device is enrolled in the requested tenant and warehouse.
class DeviceSignalingConnectionConfig {
  const DeviceSignalingConnectionConfig({
    required this.endpoint,
    required this.tenantId,
    required this.warehouseId,
    required this.deviceId,
    required this.authorizationToken,
  });

  final Uri endpoint;
  final String tenantId;
  final String warehouseId;
  final String deviceId;
  final String authorizationToken;

  void validate() {
    if (endpoint.scheme != 'wss' ||
        endpoint.host.isEmpty ||
        endpoint.userInfo.isNotEmpty ||
        endpoint.hasQuery ||
        endpoint.hasFragment) {
      throw ArgumentError(
        'Signaling endpoint must be a secure wss URI without embedded credentials.',
      );
    }

    final identifiers = <String>[tenantId, warehouseId, deviceId];
    if (identifiers.any((value) =>
        value.trim().isEmpty ||
        value.length > DeviceSignalingMessage.maxIdentifierCharacters)) {
      throw ArgumentError('Tenant, warehouse, and device IDs are required.');
    }

    if (authorizationToken.trim().isEmpty ||
        authorizationToken.length > 8192) {
      throw ArgumentError('A valid short-lived authorization token is required.');
    }
  }

  /// Checks that an outbound envelope belongs to this authenticated session.
  ///
  /// This is a client-side consistency check only. The signaling server must
  /// independently derive the sender identity from the authenticated session.
  void validateOutbound(DeviceSignalingMessage message) {
    message.validate();
    if (message.tenantId != tenantId ||
        message.warehouseId != warehouseId ||
        message.senderDeviceId != deviceId) {
      throw ArgumentError(
        'Signaling message scope does not match the authenticated device.',
      );
    }
  }

  @override
  String toString() {
    return 'DeviceSignalingConnectionConfig('
        'endpoint: $endpoint, tenantId: $tenantId, '
        'warehouseId: $warehouseId, deviceId: $deviceId, '
        'authorizationToken: [REDACTED])';
  }
}

/// Contract for the signaling control plane used to exchange WebRTC metadata.
///
/// Implementations must:
/// - authenticate using the short-lived token and verify enrollment server-side;
/// - route messages only between devices in the same tenant and warehouse;
/// - validate inbound envelopes and reject malformed or oversized messages;
/// - never send warehouse transactions or SQLite data over signaling;
/// - avoid logging tokens, SDP contents, ICE credentials, or business payloads;
/// - make close safe to call more than once and fail closed on auth/scope errors.
///
/// This interface does not implement a network connection or signaling server.
abstract interface class DeviceSignalingClient {
  Stream<DeviceSignalingState> get stateChanges;

  /// Validated signaling messages received for this authenticated device.
  Stream<DeviceSignalingMessage> get incomingMessages;

  DeviceSignalingState get state;

  Future<void> connect(DeviceSignalingConnectionConfig config);

  /// Sends one SDP, ICE, or close envelope after checking its session scope.
  Future<void> send(DeviceSignalingMessage message);

  Future<void> close();
}

/// Creates a signaling client without coupling WebRTC to a backend protocol.
abstract interface class DeviceSignalingClientFactory {
  DeviceSignalingClient create();
}
