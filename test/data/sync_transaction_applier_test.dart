import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:naeemsoft_wms/data/sync_transaction_applier.dart';
import 'package:naeemsoft_wms/data/sync_transaction_envelope.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Database database;
  const origin = '0123456789abcdef0123456789abcdef';
  const customerUid = 'cus-0123456789abcdef0123456789abcdef';
  const supplierUid = 'sup-0123456789abcdef0123456789abcdef';
  const actorId = 7;
  const applier = SyncTransactionApplier();
  const inbox = SyncTransactionInbox();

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
          await db.execute('CREATE TABLE users (id INTEGER PRIMARY KEY, username TEXT NOT NULL, is_active INTEGER NOT NULL)');
          await db.execute('CREATE TABLE customers (id INTEGER PRIMARY KEY, sync_uid TEXT NOT NULL UNIQUE)');
          await db.execute('CREATE TABLE suppliers (id INTEGER PRIMARY KEY, sync_uid TEXT NOT NULL UNIQUE)');
          await db.execute('''
            CREATE TABLE customer_payments (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              customer_id INTEGER NOT NULL,
              amount_minor INTEGER NOT NULL,
              payment_date TEXT NOT NULL,
              payment_method TEXT NOT NULL,
              reference_no TEXT,
              notes TEXT,
              due_month TEXT NOT NULL,
              created_by INTEGER,
              created_at TEXT NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE supplier_payments (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              supplier_id INTEGER NOT NULL,
              amount_minor INTEGER NOT NULL,
              payment_date TEXT NOT NULL,
              payment_method TEXT NOT NULL,
              reference_no TEXT,
              notes TEXT,
              created_by INTEGER,
              created_at TEXT NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE cashbox_transactions (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              transaction_type TEXT NOT NULL,
              amount_minor INTEGER NOT NULL,
              direction TEXT NOT NULL,
              description TEXT NOT NULL,
              created_by INTEGER,
              created_at TEXT NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TRIGGER customer_cash_insert
            AFTER INSERT ON customer_payments
            WHEN lower(NEW.payment_method)='cash'
            BEGIN
              INSERT INTO cashbox_transactions(
                transaction_type,amount_minor,direction,description,created_by,created_at
              ) VALUES('customer_receipt',NEW.amount_minor,'IN','Customer payment',NEW.created_by,NEW.created_at);
            END
          ''');
          await db.execute('''
            CREATE TRIGGER supplier_cash_insert
            AFTER INSERT ON supplier_payments
            WHEN lower(NEW.payment_method)='cash'
            BEGIN
              INSERT INTO cashbox_transactions(
                transaction_type,amount_minor,direction,description,created_by,created_at
              ) VALUES('supplier_payment',NEW.amount_minor,'OUT','Supplier payment',NEW.created_by,NEW.created_at);
            END
          ''');
          await db.execute('''
            CREATE TABLE sync_entity_identity (
              entity_type TEXT NOT NULL,
              origin_device_id TEXT NOT NULL,
              local_id TEXT NOT NULL,
              sync_uid TEXT NOT NULL UNIQUE,
              central_id TEXT,
              created_at TEXT NOT NULL,
              PRIMARY KEY(entity_type,origin_device_id,local_id)
            )
          ''');
          await db.execute('''
            CREATE TABLE sync_protocol_state (
              state_key TEXT PRIMARY KEY,
              state_value TEXT NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE sync_transaction_inbox (
              transaction_uid TEXT PRIMARY KEY,
              origin_device_id TEXT NOT NULL,
              received_at TEXT NOT NULL,
              transaction_type TEXT NOT NULL,
              schema_version INTEGER NOT NULL,
              payload_hash TEXT NOT NULL,
              payload_json TEXT NOT NULL,
              status TEXT NOT NULL DEFAULT 'received',
              central_sequence INTEGER UNIQUE,
              result_json TEXT,
              processed_at TEXT
            )
          ''');
        },
      ),
    );
    await database.insert('users', {
      'id': actorId, 'username': 'alice', 'is_active': 1,
    });
    await database.insert('customers', {'id': 10, 'sync_uid': customerUid});
    await database.insert('suppliers', {'id': 20, 'sync_uid': supplierUid});
    await database.insert('sync_protocol_state', {
      'state_key': 'central_sequence', 'state_value': '0',
    });
  });

  tearDown(() async => database.close());

  Future<SyncTransactionEnvelope> envelope({
    required String type,
    required Map<String, Object?> payload,
  }) async {
    final value = SyncTransactionEnvelope(
      transactionUid: 'abcdef0123456789abcdef0123456789',
      originDeviceId: origin,
      localSequence: 1,
      transactionType: type,
      schemaVersion: 1,
      actorId: 'alice',
      createdAt: DateTime.utc(2026, 12, 31, 10),
      payload: payload,
    );
    await database.transaction((txn) => inbox.receive(
      transaction: txn,
      envelope: value,
      payloadHash: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    ));
    return value;
  }

  test('applies cash customer payment once with one cashbox receipt', () async {
    final value = await envelope(
      type: 'payment.customer_recorded',
      payload: {
        'payment_uid': '11111111111111111111111111111111',
        'party_type': 'customer',
        'party_sync_uid': customerUid,
        'amount_minor': 12500,
        'payment_date': '2026-12-31',
        'due_month': '2026-12',
        'payment_method': 'cash',
        'reference_no': 'RCPT-1',
        'notes': 'test',
        'created_at': '2026-12-31T10:00:00.000Z',
      },
    );

    final applied = await database.transaction((txn) => applier.apply(
      transaction: txn, envelope: value, authenticatedActorId: actorId,
    ));
    final retry = await database.transaction((txn) => applier.apply(
      transaction: txn, envelope: value, authenticatedActorId: actorId,
    ));

    expect(applied['status'], 'accepted');
    expect(applied['applied'], true);
    expect(applied['central_sequence'], 1);
    expect(retry['duplicate'], true);
    expect(await database.rawQuery('SELECT * FROM customer_payments'), hasLength(1));
    expect(await database.rawQuery('SELECT * FROM cashbox_transactions'), hasLength(1));
    final cash = (await database.query('cashbox_transactions')).single;
    expect(cash['direction'], 'IN');
    expect(cash['amount_minor'], 12500);
  });

  test('non-cash supplier payment updates supplier statement but not cashbox', () async {
    final value = await envelope(
      type: 'payment.supplier_recorded',
      payload: {
        'payment_uid': '22222222222222222222222222222222',
        'party_type': 'supplier',
        'party_sync_uid': supplierUid,
        'amount_minor': 8400,
        'payment_date': '2026-12-31',
        'payment_method': 'bank',
        'reference_no': 'BANK-8',
        'notes': null,
        'created_at': '2026-12-31T10:00:00.000Z',
      },
    );

    final applied = await database.transaction((txn) => applier.apply(
      transaction: txn, envelope: value, authenticatedActorId: actorId,
    ));

    expect(applied['applied'], true);
    expect(await database.rawQuery('SELECT * FROM supplier_payments'), hasLength(1));
    expect(await database.rawQuery('SELECT * FROM cashbox_transactions'), isEmpty);
  });

  test('peer application preserves the host-assigned central sequence', () async {
    final value = await envelope(
      type: 'payment.supplier_recorded',
      payload: {
        'payment_uid': '44444444444444444444444444444444',
        'party_type': 'supplier',
        'party_sync_uid': supplierUid,
        'amount_minor': 8400,
        'payment_date': '2026-12-31',
        'payment_method': 'bank',
        'created_at': '2026-12-31T10:00:00.000Z',
      },
    );

    final applied = await database.transaction((txn) => applier.apply(
      transaction: txn,
      envelope: value,
      authenticatedActorId: actorId,
      centralSequence: 17,
    ));

    expect(applied['central_sequence'], 17);
    final state = await database.query('sync_protocol_state');
    expect(state.single['state_value'], '17');
  });

  test('missing party remains received and does not post cash', () async {
    final value = await envelope(
      type: 'payment.customer_recorded',
      payload: {
        'payment_uid': '33333333333333333333333333333333',
        'party_type': 'customer',
        'party_sync_uid': 'cus-missing-party',
        'amount_minor': 1000,
        'payment_date': '2026-12-31',
        'due_month': '2026-12',
        'payment_method': 'cash',
        'created_at': '2026-12-31T10:00:00.000Z',
      },
    );

    final result = await database.transaction((txn) => applier.apply(
      transaction: txn, envelope: value, authenticatedActorId: actorId,
    ));

    expect(result['status'], 'received');
    expect(result['applied'], false);
    expect(await database.rawQuery('SELECT * FROM customer_payments'), isEmpty);
    expect(await database.rawQuery('SELECT * FROM cashbox_transactions'), isEmpty);
  });
}
