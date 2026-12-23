import 'dart:convert';

import 'device_signaling_message.dart';

/// Strict JSON wire codec for the versioned WebSocket signaling protocol.
///
/// This codec serializes only connection-negotiation metadata. It must never
/// be reused for warehouse operations, SQLite records, or backup contents.
class DeviceSignalingWireCodec {
  static const int protocolVersion = 1;
  static const int maxWireBytes = 1024 * 1024 + 4096;

  static const Map<DeviceSignalingMessageType, String> _typeToWire = {
    DeviceSignalingMessageType.offer: 'offer',
    DeviceSignalingMessageType.answer: 'answer',
    DeviceSignalingMessageType.iceCandidate: 'ice_candidate',
    DeviceSignalingMessageType.close: 'close',
  };

  static const Map<String, DeviceSignalingMessageType> _wireToType = {
    'offer': DeviceSignalingMessageType.offer,
    'answer': DeviceSignalingMessageType.answer,
    'ice_candidate': DeviceSignalingMessageType.iceCandidate,
    'close': DeviceSignalingMessageType.close,
  };

  const DeviceSignalingWireCodec();

  String encode(DeviceSignalingMessage message) {
    message.validate();
    final json = <String, dynamic>{
      'version': protocolVersion,
      'type': _typeToWire[message.type]!,
      'tenant_id': message.tenantId,
      'warehouse_id': message.warehouseId,
      'session_id': message.sessionId,
      'message_id': message.messageId,
      'sender_device_id': message.senderDeviceId,
      'recipient_device_id': message.recipientDeviceId,
    };
    if (message.description != null) json['description'] = message.description;
    if (message.candidate != null) json['candidate'] = message.candidate;
    if (message.sdpMid != null) json['sdp_mid'] = message.sdpMid;
    if (message.sdpMLineIndex != null) {
      json['sdp_mline_index'] = message.sdpMLineIndex;
    }

    final encoded = jsonEncode(json);
    if (utf8.encode(encoded).length > maxWireBytes) {
      throw ArgumentError('Signaling envelope exceeds the wire size limit.');
    }
    return encoded;
  }

  DeviceSignalingMessage decode(String encoded) {
    if (utf8.encode(encoded).length > maxWireBytes) {
      throw const FormatException('Signaling envelope exceeds the wire size limit.');
    }

    final Object? decoded = jsonDecode(encoded);
    if (decoded is! Map) {
      throw const FormatException('Signaling envelope must be a JSON object.');
    }

    final Map<String, dynamic> json;
    try {
      json = Map<String, dynamic>.from(decoded);
    } on TypeError {
      throw const FormatException('Signaling envelope keys must be strings.');
    }

    const allowedKeys = <String>{
      'version', 'type', 'tenant_id', 'warehouse_id', 'session_id',
      'message_id', 'sender_device_id', 'recipient_device_id',
      'description', 'candidate', 'sdp_mid', 'sdp_mline_index',
    };
    if (json.keys.any((key) => !allowedKeys.contains(key))) {
      throw const FormatException('Signaling envelope contains unknown fields.');
    }
    if (json['version'] != protocolVersion) {
      throw const FormatException('Unsupported signaling protocol version.');
    }

    final typeValue = json['type'];
    final type = typeValue is String ? _wireToType[typeValue] : null;
    if (type == null) {
      throw const FormatException('Unknown signaling message type.');
    }

    String requiredString(String key) {
      final value = json[key];
      if (value is! String) {
        throw FormatException('Signaling field "$key" must be a string.');
      }
      return value;
    }

    String? optionalString(String key) {
      final value = json[key];
      if (value == null) return null;
      if (value is! String) {
        throw FormatException('Signaling field "$key" must be a string.');
      }
      return value;
    }

    final lineIndex = json['sdp_mline_index'];
    if (lineIndex != null && lineIndex is! int) {
      throw const FormatException(
        'Signaling field "sdp_mline_index" must be an integer.',
      );
    }

    final message = DeviceSignalingMessage(
      type: type,
      tenantId: requiredString('tenant_id'),
      warehouseId: requiredString('warehouse_id'),
      sessionId: requiredString('session_id'),
      messageId: requiredString('message_id'),
      senderDeviceId: requiredString('sender_device_id'),
      recipientDeviceId: requiredString('recipient_device_id'),
      description: optionalString('description'),
      candidate: optionalString('candidate'),
      sdpMid: optionalString('sdp_mid'),
      sdpMLineIndex: lineIndex as int?,
    );
    try {
      message.validate();
    } on ArgumentError catch (error) {
      throw FormatException('Invalid signaling envelope: ${error.message}');
    }
    return message;
  }
}
