import 'package:flutter_test/flutter_test.dart';
import 'package:naeemsoft_wms/data/sync_transaction_envelope.dart';

void main() {
  group('SyncTransactionEnvelope', () {
    final valid = SyncTransactionEnvelope(
      transactionUid: '0123456789abcdef0123456789abcdef',
      originDeviceId: 'abcdef0123456789abcdef0123456789',
      localSequence: 7,
      transactionType: 'document.approved',
      schemaVersion: 1,
      actorId: '42',
      createdAt: DateTime.utc(2026, 12, 31, 10),
      payload: {
        'document_uid': 'fedcba9876543210fedcba9876543210',
        'lines': [
          {'product_uid': '00112233445566778899aabbccddeeff', 'quantity': 2.5},
        ],
      },
    );

    test('round-trips a versioned business operation', () {
      final decoded = SyncTransactionEnvelope.decode(valid.encode());
      expect(decoded.transactionUid, valid.transactionUid);
      expect(decoded.originDeviceId, valid.originDeviceId);
      expect(decoded.localSequence, 7);
      expect(decoded.transactionType, 'document.approved');
      expect(decoded.schemaVersion, 1);
      expect(decoded.actorId, '42');
      expect(decoded.payload['document_uid'], valid.payload['document_uid']);
    });

    test('rejects malformed identity and sequence', () {
      expect(
        () => SyncTransactionEnvelope.decode(
          valid.encode().replaceFirst(valid.transactionUid, 'bad'),
        ),
        throwsFormatException,
      );
      expect(
        () => SyncTransactionEnvelope.decode(
          valid.encode().replaceFirst('"local_sequence":7', '"local_sequence":0'),
        ),
        throwsFormatException,
      );
    });

    test('rejects unsupported transaction type names', () {
      final invalid = SyncTransactionEnvelope(
        transactionUid: valid.transactionUid,
        originDeviceId: valid.originDeviceId,
        localSequence: 1,
        transactionType: 'Document Approved',
        schemaVersion: 1,
        createdAt: valid.createdAt,
        payload: const {},
      );
      expect(invalid.validate, throwsFormatException);
    });
  });
}
