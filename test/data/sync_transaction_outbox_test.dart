import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:naeemsoft_wms/data/sync_transaction_envelope.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Database database;
  const outbox = SyncTransactionOutbox();
  const deviceId = '0123456789abcdef0123456789abcdef';

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    database = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE sync_transaction_outbox (
              transaction_uid TEXT PRIMARY KEY,
              origin_device_id TEXT NOT NULL,
              local_sequence INTEGER NOT NULL,
              transaction_type TEXT NOT NULL,
              schema_version INTEGER NOT NULL,
              actor_id TEXT,
              created_at TEXT NOT NULL,
              payload_json TEXT NOT NULL,
              status TEXT NOT NULL DEFAULT 'pending'
                CHECK(status IN ('pending','in_flight','accepted','conflict','rejected')),
              attempts INTEGER NOT NULL DEFAULT 0,
              last_attempt_at TEXT,
              last_error TEXT,
              central_sequence INTEGER,
              UNIQUE(origin_device_id, local_sequence)
            )
          ''');
          await db.execute('''
            CREATE TABLE business_documents (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              document_no TEXT NOT NULL
            )
          ''');
        },
      ),
    );
  });

  tearDown(() async => database.close());

  Future<SyncTransactionEnvelope> enqueue(String documentNo) {
    return database.transaction((txn) async {
      final documentId = await txn.insert('business_documents', {
        'document_no': documentNo,
      });
      return outbox.enqueue(
        transaction: txn,
        originDeviceId: deviceId,
        transactionType: 'document.draft_created',
        schemaVersion: 1,
        actorId: 'user-7',
        payload: {
          'document_uid': 'document-$documentId',
          'document_no': documentNo,
        },
        createdAt: DateTime.utc(2026, 12, 31, 10),
      );
    });
  }

  test('commits the business write and its outbox envelope together', () async {
    final envelope = await enqueue('RCV-001');

    expect(await database.rawQuery('SELECT * FROM business_documents'), hasLength(1));
    final pending = await outbox.pending(
      database: database,
      originDeviceId: deviceId,
    );
    expect(pending, hasLength(1));
    expect(pending.single.transactionUid, envelope.transactionUid);
    expect(pending.single.localSequence, 1);
    expect(pending.single.payload['document_no'], 'RCV-001');
  });

  test('rolls back the business write when outbox capture fails', () async {
    await expectLater(
      database.transaction((txn) async {
        await txn.insert('business_documents', {'document_no': 'RCV-ROLLBACK'});
        await outbox.enqueue(
          transaction: txn,
          originDeviceId: 'invalid-device',
          transactionType: 'document.draft_created',
          schemaVersion: 1,
          payload: const {},
        );
      }),
      throwsArgumentError,
    );

    expect(await database.rawQuery('SELECT * FROM business_documents'), isEmpty);
    expect(await database.rawQuery('SELECT * FROM sync_transaction_outbox'), isEmpty);
  });

  test('assigns increasing local sequences per originating device', () async {
    final first = await enqueue('RCV-001');
    final second = await enqueue('RCV-002');

    expect(first.localSequence, 1);
    expect(second.localSequence, 2);
    expect(second.originDeviceId, first.originDeviceId);
  });

  test('only marks an existing pending envelope accepted once', () async {
    final envelope = await enqueue('RCV-001');

    await database.transaction((txn) => outbox.markAccepted(
      transaction: txn,
      transactionUid: envelope.transactionUid,
      centralSequence: 91,
    ));

    final rows = await database.query(
      'sync_transaction_outbox',
      where: 'transaction_uid=?',
      whereArgs: [envelope.transactionUid],
    );
    expect(rows.single['status'], 'accepted');
    expect(rows.single['central_sequence'], 91);

    await expectLater(
      database.transaction((txn) => outbox.markAccepted(
        transaction: txn,
        transactionUid: envelope.transactionUid,
        centralSequence: 92,
      )),
      throwsStateError,
    );
  });
}
