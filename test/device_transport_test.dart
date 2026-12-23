import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:naeemsoft_wms/data/device_transport.dart';

void main() {
  group('DeviceTransportPeer', () {
    test('accepts a fully scoped enrolled peer', () {
      const peer = DeviceTransportPeer(
        tenantId: 'tenant-a',
        warehouseId: 'warehouse-a',
        deviceId: 'device-secondary',
      );

      expect(peer.validate, returnsNormally);
    });

    test('rejects missing tenant, warehouse, or device identity', () {
      const peer = DeviceTransportPeer(
        tenantId: 'tenant-a',
        warehouseId: '',
        deviceId: 'device-secondary',
      );

      expect(peer.validate, throwsArgumentError);
    });
  });

  group('DeviceTransportPacket', () {
    DeviceTransportPacket validPacket({
      int protocolVersion = DeviceTransportPacket.currentProtocolVersion,
      Uint8List? payload,
    }) {
      return DeviceTransportPacket(
        protocolVersion: protocolVersion,
        tenantId: 'tenant-a',
        warehouseId: 'warehouse-a',
        messageId: 'message-001',
        senderDeviceId: 'device-primary',
        recipientDeviceId: 'device-secondary',
        payload: payload ?? Uint8List.fromList([1, 2, 3]),
      );
    }

    test('accepts a valid packet', () {
      expect(validPacket().validate, returnsNormally);
    });

    test('copies payload bytes so caller mutation cannot alter the packet', () {
      final source = Uint8List.fromList([1, 2, 3]);
      final packet = validPacket(payload: source);

      source[0] = 99;

      expect(packet.payload, [1, 2, 3]);
    });

    test('rejects an unsupported protocol version', () {
      expect(
        validPacket(protocolVersion: 99).validate,
        throwsArgumentError,
      );
    });

    test('rejects missing tenant or peer routing identity', () {
      final packet = DeviceTransportPacket(
        protocolVersion: DeviceTransportPacket.currentProtocolVersion,
        tenantId: 'tenant-a',
        warehouseId: 'warehouse-a',
        messageId: 'message-001',
        senderDeviceId: 'device-primary',
        recipientDeviceId: '',
        payload: Uint8List.fromList([1]),
      );

      expect(packet.validate, throwsArgumentError);
    });

    test('rejects empty payloads', () {
      expect(
        validPacket(payload: Uint8List(0)).validate,
        throwsArgumentError,
      );
    });

    test('rejects payloads larger than the transport limit', () {
      expect(
        validPacket(
          payload: Uint8List(DeviceTransportPacket.maxPayloadBytes + 1),
        ).validate,
        throwsArgumentError,
      );
    });
  });
}
