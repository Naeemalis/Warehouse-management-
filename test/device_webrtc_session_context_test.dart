import 'package:flutter_test/flutter_test.dart';
import 'package:naeemsoft_wms/data/device_transport.dart';
import 'package:naeemsoft_wms/data/device_webrtc_session_context.dart';

void main() {
  DeviceWebRtcSessionContext createContext({
    String sessionId = 'session-001',
    String tenantId = 'tenant-001',
    String warehouseId = 'warehouse-001',
    String localDeviceId = 'device-primary',
    DeviceTransportPeer? peer,
    DeviceWebRtcRole role = DeviceWebRtcRole.offerer,
  }) {
    return DeviceWebRtcSessionContext(
      sessionId: sessionId,
      tenantId: tenantId,
      warehouseId: warehouseId,
      localDeviceId: localDeviceId,
      peer: peer ??
          const DeviceTransportPeer(
            tenantId: 'tenant-001',
            warehouseId: 'warehouse-001',
            deviceId: 'device-secondary',
          ),
      role: role,
    );
  }

  group('DeviceWebRtcSessionContext', () {
    test('accepts a valid offerer session', () {
      expect(createContext().validate, returnsNormally);
    });

    test('accepts a valid answerer session', () {
      expect(
        createContext(role: DeviceWebRtcRole.answerer).validate,
        returnsNormally,
      );
    });

    test('rejects an empty session identifier', () {
      expect(
        () => createContext(sessionId: ' ').validate(),
        throwsArgumentError,
      );
    });

    test('rejects a peer from another tenant', () {
      expect(
        () => createContext(
          peer: const DeviceTransportPeer(
            tenantId: 'other-tenant',
            warehouseId: 'warehouse-001',
            deviceId: 'device-secondary',
          ),
        ).validate(),
        throwsArgumentError,
      );
    });

    test('rejects a peer from another warehouse', () {
      expect(
        () => createContext(
          peer: const DeviceTransportPeer(
            tenantId: 'tenant-001',
            warehouseId: 'other-warehouse',
            deviceId: 'device-secondary',
          ),
        ).validate(),
        throwsArgumentError,
      );
    });

    test('rejects a session to the local device', () {
      expect(
        () => createContext(
          peer: const DeviceTransportPeer(
            tenantId: 'tenant-001',
            warehouseId: 'warehouse-001',
            deviceId: 'device-primary',
          ),
        ).validate(),
        throwsArgumentError,
      );
    });

    test('rejects oversized identifiers', () {
      expect(
        () => createContext(sessionId: 's' * 257).validate(),
        throwsArgumentError,
      );
    });
  });
}
