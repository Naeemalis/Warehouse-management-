import 'package:flutter_test/flutter_test.dart';
import 'package:naeemsoft_wms/data/device_sync_service.dart';

void main() {
  group('device transport fail-closed guard', () {
    test('host listener refuses to start without verified TLS', () async {
      await expectLater(
        DeviceSyncService.instance.startHost(),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('Verified HTTPS transport is not implemented yet'),
          ),
        ),
      );
    });

    test('enrollment rejects cleartext HTTP before sending pairing data', () async {
      await expectLater(
        DeviceSyncService.instance.registerWithHost(
          host: 'http://127.0.0.1:8787',
          pairingCode: '123456',
          deviceLabel: 'Test client',
          deviceRole: 'cashier',
        ),
        throwsArgumentError,
      );
    });

    test('HTTPS enrollment remains blocked until certificate verification exists', () async {
      await expectLater(
        DeviceSyncService.instance.registerWithHost(
          host: 'https://127.0.0.1:8787',
          pairingCode: '123456',
          deviceLabel: 'Test client',
          deviceRole: 'cashier',
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('Verified HTTPS transport is not implemented yet'),
          ),
        ),
      );
    });
  });
}
