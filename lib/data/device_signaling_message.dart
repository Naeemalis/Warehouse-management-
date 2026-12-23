/// Tenant-scoped signaling envelopes used only to negotiate WebRTC sessions.
///
/// Signaling carries SDP and ICE metadata, never warehouse transactions.
/// The signaling service must authenticate the sender, verify both devices
/// belong to the same tenant/warehouse, and authorize the recipient.
enum DeviceSignalingMessageType {
  offer,
  answer,
  iceCandidate,
  close,
}

class DeviceSignalingMessage {
  const DeviceSignalingMessage({
    required this.type,
    required this.tenantId,
    required this.warehouseId,
    required this.sessionId,
    required this.messageId,
    required this.senderDeviceId,
    required this.recipientDeviceId,
    this.description,
    this.candidate,
    this.sdpMid,
    this.sdpMLineIndex,
  });

  static const int maxDescriptionCharacters = 256 * 1024;
  static const int maxCandidateCharacters = 16 * 1024;
  static const int maxIdentifierCharacters = 256;

  final DeviceSignalingMessageType type;
  final String tenantId;
  final String warehouseId;
  final String sessionId;
  final String messageId;
  final String senderDeviceId;
  final String recipientDeviceId;
  final String? description;
  final String? candidate;
  final String? sdpMid;
  final int? sdpMLineIndex;

  void validate() {
    final identifiers = <String>[
      tenantId,
      warehouseId,
      sessionId,
      messageId,
      senderDeviceId,
      recipientDeviceId,
    ];
    if (identifiers.any((value) =>
        value.trim().isEmpty || value.length > maxIdentifierCharacters)) {
      throw ArgumentError('Signaling scope and identity fields are required.');
    }
    if (senderDeviceId == recipientDeviceId) {
      throw ArgumentError('A device cannot signal itself.');
    }

    switch (type) {
      case DeviceSignalingMessageType.offer:
      case DeviceSignalingMessageType.answer:
        if (description == null ||
            description!.trim().isEmpty ||
            description!.length > maxDescriptionCharacters ||
            candidate != null ||
            sdpMid != null ||
            sdpMLineIndex != null) {
          throw ArgumentError('Invalid SDP signaling message.');
        }
      case DeviceSignalingMessageType.iceCandidate:
        if (candidate == null ||
            candidate!.trim().isEmpty ||
            candidate!.length > maxCandidateCharacters ||
            description != null ||
            (sdpMLineIndex != null && sdpMLineIndex! < 0)) {
          throw ArgumentError('Invalid ICE candidate signaling message.');
        }
      case DeviceSignalingMessageType.close:
        if (description != null ||
            candidate != null ||
            sdpMid != null ||
            sdpMLineIndex != null) {
          throw ArgumentError('Close messages cannot contain negotiation data.');
        }
    }
  }
}
