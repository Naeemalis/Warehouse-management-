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
          await db.execute('CREATE TABLE products (id INTEGER PRIMARY KEY, sync_uid TEXT NOT NULL UNIQUE, is_active INTEGER NOT NULL)');
          await db.execute('CREATE TABLE product_units (id INTEGER PRIMARY KEY, sync_uid TEXT NOT NULL UNIQUE, product_id INTEGER NOT NULL, is_active INTEGER NOT NULL)');
          await db.execute('CREATE TABLE stock_locations (id INTEGER PRIMARY KEY, code TEXT NOT NULL UNIQUE, is_active INTEGER NOT NULL)');
          await db.execute('''
            CREATE TABLE documents (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              document_no TEXT NOT NULL UNIQUE,
              kind TEXT NOT NULL,
              document_type TEXT NOT NULL,
              status TEXT NOT NULL,
              party_type TEXT,
              party_id INTEGER,
              party_name_snapshot TEXT,
              notes TEXT,
              reference_document_id INTEGER,
              stock_location_id INTEGER,
              created_by INTEGER,
              created_at TEXT NOT NULL,
              submitted_at TEXT,
              approved_by INTEGER,
              approved_at TEXT,
              rejection_reason TEXT,
              delivery_status TEXT NOT NULL,
              delivered_by INTEGER,
              delivered_at TEXT,
              recipient_name TEXT,
              recipient_signature_note TEXT
            )
          ''');
          await db.execute('''
            CREATE TABLE document_lines (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              document_id INTEGER NOT NULL,
              product_id INTEGER NOT NULL,
              product_name_snapshot TEXT NOT NULL,
              unit_name_snapshot TEXT NOT NULL,
              entered_quantity REAL NOT NULL,
              factor_to_base_snapshot REAL NOT NULL,
              base_quantity REAL NOT NULL,
              unit_price_minor INTEGER NOT NULL,
              packaging_note TEXT,
              created_at TEXT NOT NULL,
              reference_document_line_id INTEGER
            )
          ''');
          await db.execute('''
            CREATE TABLE document_line_expiry_splits (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              document_line_id INTEGER NOT NULL,
              expiry_date TEXT,
              entered_quantity REAL NOT NULL,
              unit_name_snapshot TEXT NOT NULL,
              factor_to_base_snapshot REAL NOT NULL,
              quantity_base REAL NOT NULL,
              created_at TEXT NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE approval_history (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              document_id INTEGER NOT NULL,
              action TEXT NOT NULL,
              actor_id INTEGER,
              actor_name_snapshot TEXT,
              notes TEXT,
              created_at TEXT NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE stock_movements (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              document_id INTEGER NOT NULL,
              document_line_id INTEGER NOT NULL,
              product_id INTEGER NOT NULL,
              direction TEXT NOT NULL,
              quantity_base REAL NOT NULL,
              created_by INTEGER,
              stock_location_id INTEGER,
              created_at TEXT NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE stock_batches (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              product_id INTEGER NOT NULL,
              receipt_document_id INTEGER NOT NULL,
              receipt_document_line_id INTEGER NOT NULL,
              stock_location_id INTEGER,
              expiry_date TEXT,
              received_quantity_base REAL NOT NULL,
              received_quantity REAL NOT NULL,
              unit_name_snapshot TEXT NOT NULL,
              factor_to_base_snapshot REAL NOT NULL,
              created_at TEXT NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE stock_movement_allocations (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              stock_movement_id INTEGER NOT NULL,
              batch_id INTEGER NOT NULL,
              quantity_base REAL NOT NULL,
              entered_quantity REAL NOT NULL,
              unit_name_snapshot TEXT NOT NULL,
              factor_to_base_snapshot REAL NOT NULL
            )
          ''');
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
          await db.execute('CREATE TABLE app_settings (setting_key TEXT PRIMARY KEY, setting_value TEXT NOT NULL)');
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
    await database.insert('stock_locations', {'id': 1, 'code': 'COMMERCIAL_MAIN', 'is_active': 1});
    await database.insert('sync_protocol_state', {
      'state_key': 'central_sequence', 'state_value': '0',
    });
  });

  tearDown(() async => database.close());

  Future<SyncTransactionEnvelope> envelope({
    required String type,
    required Map<String, Object?> payload,
    String transactionUid = 'abcdef0123456789abcdef0123456789',
  }) async {
    final value = SyncTransactionEnvelope(
      transactionUid: transactionUid,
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

  test('applies manual operating expense movement exactly once', () async {
    final value = await envelope(
      type: 'cashbox.movement_recorded',
      payload: {
        'movement_uid': 'abababababababababababababababab',
        'transaction_type': 'operating_expense',
        'amount_minor': 4500, 'direction': 'OUT',
        'description': 'Warehouse electricity',
        'created_by_username': 'alice',
        'created_at': '2026-12-31T10:00:00.000Z',
      },
    );
    final applied = await database.transaction((txn) => applier.apply(
      transaction: txn, envelope: value, authenticatedActorId: actorId,
    ));
    final retry = await database.transaction((txn) => applier.apply(
      transaction: txn, envelope: value, authenticatedActorId: actorId,
    ));
    expect(applied['applied'], true);
    expect(retry['duplicate'], true);
    final rows = await database.query('cashbox_transactions');
    expect(rows, hasLength(1));
    expect(rows.single['transaction_type'], 'operating_expense');
    expect(rows.single['amount_minor'], 4500);
    expect(rows.single['created_by'], actorId);
  });

  test('replicates cashbox opening balance setting', () async {
    final value = await envelope(
      type: 'cashbox.opening_balance_set',
      transactionUid: 'cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd',
      payload: {
        'amount_minor': 125000,
        'changed_by_username': 'alice',
        'changed_at': '2026-12-31T10:05:00.000Z',
      },
    );
    final result = await database.transaction((txn) => applier.apply(
      transaction: txn, envelope: value, authenticatedActorId: actorId,
    ));
    expect(result['applied'], true);
    final rows = await database.query('app_settings',
      where: 'setting_key=?', whereArgs: ['cashbox_opening_balance_minor']);
    expect(rows.single['setting_value'], '125000');
  });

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
    expect(await database.rawQuery('SELECT * FROM cashbox_transactions'), hasLength(0));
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


  test('applies a portable receipt draft with stable document, line and split identities', () async {
    const productUid = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    const unitUid = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    const documentUid = 'cccccccccccccccccccccccccccccccc';
    const lineUid = 'dddddddddddddddddddddddddddddddd';
    const splitUid = 'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee';
    await database.insert('products', {'id': 30, 'sync_uid': productUid, 'is_active': 1});
    await database.insert('product_units', {
      'id': 40, 'sync_uid': unitUid, 'product_id': 30, 'is_active': 1,
    });
    final value = await envelope(
      type: 'document.draft_created',
      payload: {
        'document_uid': documentUid,
        'document_no': 'RC-REMOTE-1',
        'kind': 'receipt',
        'document_type': 'standard',
        'status': 'draft',
        'party_type': 'supplier',
        'party_sync_uid': supplierUid,
        'party_name_snapshot': 'Supplier',
        'notes': 'Remote draft',
        'reference_document_uid': null,
        'stock_location_code': 'COMMERCIAL_MAIN',
        'created_by_username': 'alice',
        'created_at': '2026-12-31T10:00:00.000Z',
        'delivery_status': 'not_ready',
        'lines': [
          {
            'line_uid': lineUid,
            'product_sync_uid': productUid,
            'product_name_snapshot': 'Rice',
            'product_unit_sync_uid': unitUid,
            'unit_name_snapshot': 'bag',
            'entered_quantity': 2,
            'factor_to_base_snapshot': 1,
            'base_quantity': 2,
            'unit_price_minor': 12500,
            'packaging_note': null,
            'reference_document_line_uid': null,
            'created_at': '2026-12-31T10:00:00.000Z',
            'expiry_splits': [
              {
                'split_uid': splitUid,
                'expiry_date': '2027-12-31',
                'entered_quantity': 2,
                'unit_name_snapshot': 'bag',
                'factor_to_base_snapshot': 1,
                'quantity_base': 2,
                'created_at': '2026-12-31T10:00:00.000Z',
              },
            ],
          },
        ],
        'stock_movements': [],
      },
    );

    final result = await database.transaction((txn) => applier.apply(
      transaction: txn, envelope: value, authenticatedActorId: actorId,
    ));

    expect(result['status'], 'accepted');
    expect(result['applied'], true);
    expect(await database.rawQuery('SELECT * FROM documents'), hasLength(1));
    expect(await database.rawQuery('SELECT * FROM document_lines'), hasLength(1));
    expect(await database.rawQuery('SELECT * FROM document_line_expiry_splits'), hasLength(1));
    final identityRows = await database.query('sync_entity_identity');
    expect(identityRows.map((row) => row['sync_uid']).toSet(),
      containsAll([documentUid, lineUid, splitUid]));
    expect(await database.rawQuery('SELECT * FROM stock_movements'), hasLength(0));
  });

  test('replicates document submission and rejection with approval history', () async {
    const productUid = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    const unitUid = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    const documentUid = 'cccccccccccccccccccccccccccccccc';
    const lineUid = 'dddddddddddddddddddddddddddddddd';
    await database.insert('products', {'id': 30, 'sync_uid': productUid, 'is_active': 1});
    await database.insert('product_units', {'id': 40, 'sync_uid': unitUid, 'product_id': 30, 'is_active': 1});
    final draft = await envelope(type: 'document.draft_created', payload: {
      'document_uid': documentUid, 'document_no': 'IS-LIFECYCLE-1',
      'kind': 'issue', 'document_type': 'standard', 'status': 'draft',
      'party_type': null, 'party_sync_uid': null, 'party_name_snapshot': null,
      'notes': null, 'reference_document_uid': null, 'stock_location_code': null,
      'created_by_username': 'alice', 'created_at': '2026-12-31T10:00:00.000Z',
      'delivery_status': 'not_ready',
      'lines': [{
        'line_uid': lineUid, 'product_sync_uid': productUid,
        'product_name_snapshot': 'Rice', 'product_unit_sync_uid': unitUid,
        'unit_name_snapshot': 'piece', 'entered_quantity': 1,
        'factor_to_base_snapshot': 1, 'base_quantity': 1,
        'unit_price_minor': 100, 'packaging_note': null,
        'reference_document_line_uid': null,
        'created_at': '2026-12-31T10:00:00.000Z', 'expiry_splits': [],
      }], 'stock_movements': [],
    });
    final draftResult = await database.transaction((txn) => applier.apply(
      transaction: txn, envelope: draft, authenticatedActorId: actorId,
    ));
    expect(draftResult['applied'], true);
    final submitted = await envelope(
      type: 'document.submitted',
      transactionUid: '11111111111111111111111111111111',
      payload: {
        'document_uid': documentUid, 'status': 'pending_approval',
        'submitted_at': '2026-12-31T10:01:00.000Z',
        'approval_history': [{
          'history_uid': '22222222222222222222222222222222',
          'action': 'submitted', 'actor_username': 'alice',
          'actor_name_snapshot': 'Alice', 'notes': null,
          'created_at': '2026-12-31T10:01:00.000Z',
        }],
      },
    );
    final submitResult = await database.transaction((txn) => applier.apply(
      transaction: txn, envelope: submitted, authenticatedActorId: actorId,
    ));
    expect(submitResult['applied'], true);
    expect((await database.query('documents')).single['status'], 'pending_approval');
    final rejected = await envelope(
      type: 'document.rejected',
      transactionUid: '33333333333333333333333333333333',
      payload: {
        'document_uid': documentUid, 'status': 'rejected',
        'rejection_reason': 'Incorrect quantity',
        'approval_history': [
          {
            'history_uid': '22222222222222222222222222222222',
            'action': 'submitted', 'actor_username': 'alice',
            'actor_name_snapshot': 'Alice', 'notes': null,
            'created_at': '2026-12-31T10:01:00.000Z',
          },
          {
            'history_uid': '44444444444444444444444444444444',
            'action': 'rejected', 'actor_username': 'alice',
            'actor_name_snapshot': 'Alice', 'notes': 'Incorrect quantity',
            'created_at': '2026-12-31T10:02:00.000Z',
          },
        ],
      },
    );
    final rejectResult = await database.transaction((txn) => applier.apply(
      transaction: txn, envelope: rejected, authenticatedActorId: actorId,
    ));
    expect(rejectResult['applied'], true);
    expect((await database.query('documents')).single['status'], 'rejected');
    expect((await database.query('documents')).single['rejection_reason'], 'Incorrect quantity');
    expect(await database.query('approval_history'), hasLength(2));
  });

  test('approving a receipt applies its stock movement, FIFO batch and allocation atomically', () async {
    const productUid = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    const unitUid = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    const documentUid = 'cccccccccccccccccccccccccccccccc';
    const lineUid = 'dddddddddddddddddddddddddddddddd';
    const historySubmittedUid = 'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee';
    const historyApprovedUid = 'ffffffffffffffffffffffffffffffff';
    const movementUid = '11111111111111111111111111111111';
    const batchUid = '22222222222222222222222222222222';
    const allocationUid = '33333333333333333333333333333333';
    await database.insert('products', {'id': 30, 'sync_uid': productUid, 'is_active': 1});
    await database.insert('product_units', {'id': 40, 'sync_uid': unitUid, 'product_id': 30, 'is_active': 1});
    final draft = await envelope(type: 'document.draft_created', payload: {
      'document_uid': documentUid, 'document_no': 'RC-APPROVE-1',
      'kind': 'receipt', 'document_type': 'standard', 'status': 'draft',
      'party_type': 'warehouse', 'party_sync_uid': null,
      'party_name_snapshot': 'Supplier', 'notes': null,
      'reference_document_uid': null, 'stock_location_code': null,
      'created_by_username': 'alice', 'created_at': '2026-12-31T10:00:00.000Z',
      'delivery_status': 'not_ready',
      'lines': [{
        'line_uid': lineUid, 'product_sync_uid': productUid,
        'product_name_snapshot': 'Rice', 'product_unit_sync_uid': unitUid,
        'unit_name_snapshot': 'bag', 'entered_quantity': 2,
        'factor_to_base_snapshot': 1, 'base_quantity': 2,
        'unit_price_minor': 100, 'packaging_note': null,
        'reference_document_line_uid': null,
        'created_at': '2026-12-31T10:00:00.000Z', 'expiry_splits': [],
      }], 'stock_movements': [],
    });
    final draftResult = await database.transaction((txn) => applier.apply(
      transaction: txn, envelope: draft, authenticatedActorId: actorId,
    ));
    expect(draftResult['applied'], true);
    final submitted = await envelope(
      type: 'document.submitted',
      transactionUid: '44444444444444444444444444444444',
      payload: {
        'document_uid': documentUid, 'status': 'pending_approval',
        'submitted_at': '2026-12-31T10:01:00.000Z',
        'approval_history': [{
          'history_uid': historySubmittedUid, 'action': 'submitted',
          'actor_username': 'alice', 'actor_name_snapshot': 'Alice',
          'notes': null, 'created_at': '2026-12-31T10:01:00.000Z',
        }],
      },
    );
    final submitResult = await database.transaction((txn) => applier.apply(
      transaction: txn, envelope: submitted, authenticatedActorId: actorId,
    ));
    expect(submitResult['applied'], true);
    final approved = await envelope(
      type: 'document.approved',
      transactionUid: '55555555555555555555555555555555',
      payload: {
        'document_uid': documentUid, 'status': 'approved',
        'approved_by_username': 'alice',
        'approved_at': '2026-12-31T10:02:00.000Z',
        'delivery_status': 'not_ready',
        'stock_movements': [{
          'movement_uid': movementUid, 'document_line_uid': lineUid,
          'product_sync_uid': productUid, 'direction': 'IN',
          'quantity_base': 2, 'created_by': 'alice',
          'created_at': '2026-12-31T10:02:00.000Z',
          'allocations': [{
            'allocation_uid': allocationUid, 'batch_uid': batchUid,
            'batch_product_sync_uid': productUid,
            'receipt_document_uid': documentUid,
            'receipt_document_line_uid': lineUid,
            'batch_expiry_date': '2027-12-31',
            'batch_received_quantity_base': 2, 'batch_received_quantity': 2,
            'batch_unit_name_snapshot': 'bag', 'batch_factor_to_base_snapshot': 1,
            'batch_created_at': '2026-12-31T10:02:00.000Z',
            'quantity_base': 2, 'entered_quantity': 2,
            'unit_name_snapshot': 'bag', 'factor_to_base_snapshot': 1,
          }],
        }],
        'approval_history': [
          {
            'history_uid': historySubmittedUid, 'action': 'submitted',
            'actor_username': 'alice', 'actor_name_snapshot': 'Alice',
            'notes': null, 'created_at': '2026-12-31T10:01:00.000Z',
          },
          {
            'history_uid': historyApprovedUid, 'action': 'approved',
            'actor_username': 'alice', 'actor_name_snapshot': 'Alice',
            'notes': null, 'created_at': '2026-12-31T10:02:00.000Z',
          },
        ],
      },
    );
    final approvalResult = await database.transaction((txn) => applier.apply(
      transaction: txn, envelope: approved, authenticatedActorId: actorId,
    ));
    expect(approvalResult['applied'], true);
    expect((await database.query('documents')).single['status'], 'approved');
    expect(await database.query('stock_movements'), hasLength(1));
    expect(await database.query('stock_batches'), hasLength(1));
    expect(await database.query('stock_movement_allocations'), hasLength(1));
    expect(await database.query('approval_history'), hasLength(2));
    final stableUids = (await database.query('sync_entity_identity')).map((row) => row['sync_uid']).toSet();
    expect(stableUids, containsAll([movementUid, batchUid, allocationUid]));
  });

  test('replicates receipt stock reversal before marking the original invoice cancelled', () async {
    const productUid = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    const unitUid = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    const originalUid = 'cccccccccccccccccccccccccccccccc';
    const originalLineUid = 'dddddddddddddddddddddddddddddddd';
    const batchUid = 'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee';
    await database.insert('products', {'id': 30, 'sync_uid': productUid, 'is_active': 1});
    await database.insert('product_units', {'id': 40, 'sync_uid': unitUid, 'product_id': 30, 'is_active': 1});
    final originalDraft = await envelope(type: 'document.draft_created', payload: {
      'document_uid': originalUid, 'document_no': 'RC-CANCEL-1',
      'kind': 'receipt', 'document_type': 'standard', 'status': 'draft',
      'party_type': 'supplier', 'party_sync_uid': supplierUid,
      'party_name_snapshot': 'Supplier', 'notes': null,
      'reference_document_uid': null, 'stock_location_code': 'COMMERCIAL_MAIN',
      'created_by_username': 'alice', 'created_at': '2026-12-31T10:00:00.000Z',
      'delivery_status': 'not_ready',
      'lines': [{
        'line_uid': originalLineUid, 'product_sync_uid': productUid,
        'product_name_snapshot': 'Rice', 'product_unit_sync_uid': unitUid,
        'unit_name_snapshot': 'bag', 'entered_quantity': 3,
        'factor_to_base_snapshot': 1, 'base_quantity': 3,
        'unit_price_minor': 100, 'packaging_note': null,
        'reference_document_line_uid': null,
        'created_at': '2026-12-31T10:00:00.000Z', 'expiry_splits': [],
      }], 'stock_movements': [],
    });
    await database.transaction((txn) => applier.apply(
      transaction: txn, envelope: originalDraft, authenticatedActorId: actorId,
    ));
    final submitted = await envelope(type: 'document.submitted',
      transactionUid: '11111111111111111111111111111111', payload: {
        'document_uid': originalUid, 'status': 'pending_approval',
        'submitted_at': '2026-12-31T10:01:00.000Z', 'approval_history': [{
          'history_uid': '12121212121212121212121212121212',
          'action': 'submitted', 'actor_username': 'alice',
          'actor_name_snapshot': 'Alice', 'notes': null,
          'created_at': '2026-12-31T10:01:00.000Z',
        }],
      });
    await database.transaction((txn) => applier.apply(
      transaction: txn, envelope: submitted, authenticatedActorId: actorId,
    ));
    final approved = await envelope(type: 'document.approved',
      transactionUid: '13131313131313131313131313131313', payload: {
        'document_uid': originalUid, 'status': 'approved',
        'approved_by_username': 'alice', 'approved_at': '2026-12-31T10:02:00.000Z',
        'delivery_status': 'not_ready', 'stock_movements': [{
          'movement_uid': '14141414141414141414141414141414',
          'document_line_uid': originalLineUid, 'product_sync_uid': productUid,
          'direction': 'IN', 'quantity_base': 3, 'created_by': 'alice',
          'created_at': '2026-12-31T10:02:00.000Z', 'allocations': [{
            'allocation_uid': '15151515151515151515151515151515',
            'batch_uid': batchUid, 'batch_product_sync_uid': productUid,
            'receipt_document_uid': originalUid,
            'receipt_document_line_uid': originalLineUid,
            'batch_expiry_date': null, 'batch_received_quantity_base': 3,
            'batch_received_quantity': 3, 'batch_unit_name_snapshot': 'bag',
            'batch_factor_to_base_snapshot': 1, 'batch_created_at': '2026-12-31T10:02:00.000Z',
            'quantity_base': 3, 'entered_quantity': 3,
            'unit_name_snapshot': 'bag', 'factor_to_base_snapshot': 1,
          }],
        }],
        'approval_history': [
          {'history_uid': '12121212121212121212121212121212', 'action': 'submitted', 'actor_username': 'alice', 'actor_name_snapshot': 'Alice', 'notes': null, 'created_at': '2026-12-31T10:01:00.000Z'},
          {'history_uid': '16161616161616161616161616161616', 'action': 'approved', 'actor_username': 'alice', 'actor_name_snapshot': 'Alice', 'notes': null, 'created_at': '2026-12-31T10:02:00.000Z'},
        ],
      });
    await database.transaction((txn) => applier.apply(
      transaction: txn, envelope: approved, authenticatedActorId: actorId,
    ));
    const reversalUid = '17171717171717171717171717171717';
    const reversalLineUid = '18181818181818181818181818181818';
    final reversal = await envelope(type: 'document.reversal_created',
      transactionUid: '19191919191919191919191919191919', payload: {
        'document_uid': reversalUid, 'document_no': 'REV-RC-CANCEL-1',
        'kind': 'adjustment', 'document_type': 'standard', 'status': 'approved',
        'party_type': 'supplier', 'party_sync_uid': supplierUid,
        'party_name_snapshot': 'Supplier', 'notes': 'Cancellation reversal',
        'reference_document_uid': originalUid, 'stock_location_code': 'COMMERCIAL_MAIN',
        'created_by_username': 'alice', 'created_at': '2026-12-31T10:03:00.000Z',
        'delivery_status': 'not_ready', 'approved_by_username': 'alice',
        'approved_at': '2026-12-31T10:03:00.000Z',
        'lines': [{
          'line_uid': reversalLineUid, 'product_sync_uid': productUid,
          'product_name_snapshot': 'Rice', 'product_unit_sync_uid': unitUid,
          'unit_name_snapshot': 'bag', 'entered_quantity': 3,
          'factor_to_base_snapshot': 1, 'base_quantity': 3,
          'unit_price_minor': 100, 'packaging_note': 'Cancellation reversal',
          'reference_document_line_uid': originalLineUid,
          'created_at': '2026-12-31T10:03:00.000Z', 'expiry_splits': [],
        }],
        'stock_movements': [{
          'movement_uid': '20202020202020202020202020202020',
          'document_line_uid': reversalLineUid, 'product_sync_uid': productUid,
          'direction': 'OUT', 'quantity_base': 3, 'created_by': 'alice',
          'created_at': '2026-12-31T10:03:00.000Z', 'allocations': [{
            'allocation_uid': '21212121212121212121212121212121',
            'batch_uid': batchUid, 'batch_product_sync_uid': productUid,
            'receipt_document_uid': originalUid,
            'receipt_document_line_uid': originalLineUid,
            'batch_expiry_date': null, 'batch_received_quantity_base': 3,
            'batch_received_quantity': 3, 'batch_unit_name_snapshot': 'bag',
            'batch_factor_to_base_snapshot': 1, 'batch_created_at': '2026-12-31T10:02:00.000Z',
            'quantity_base': 3, 'entered_quantity': 3,
            'unit_name_snapshot': 'bag', 'factor_to_base_snapshot': 1,
          }],
        }], 'approval_history': [],
      });
    final reversalResult = await database.transaction((txn) => applier.apply(
      transaction: txn, envelope: reversal, authenticatedActorId: actorId,
    ));
    expect(reversalResult['applied'], true);
    final cancelled = await envelope(type: 'document.cancelled',
      transactionUid: '22222222222222222222222222222222', payload: {
        'document_uid': originalUid, 'status': 'cancelled',
        'rejection_reason': 'Cancelled by user',
        'approval_history': [
          {'history_uid': '12121212121212121212121212121212', 'action': 'submitted', 'actor_username': 'alice', 'actor_name_snapshot': 'Alice', 'notes': null, 'created_at': '2026-12-31T10:01:00.000Z'},
          {'history_uid': '16161616161616161616161616161616', 'action': 'approved', 'actor_username': 'alice', 'actor_name_snapshot': 'Alice', 'notes': null, 'created_at': '2026-12-31T10:02:00.000Z'},
          {'history_uid': '23232323232323232323232323232323', 'action': 'cancelled', 'actor_username': 'alice', 'actor_name_snapshot': 'Alice', 'notes': 'Cancelled by user', 'created_at': '2026-12-31T10:04:00.000Z'},
        ],
      });
    final cancelResult = await database.transaction((txn) => applier.apply(
      transaction: txn, envelope: cancelled, authenticatedActorId: actorId,
    ));
    expect(cancelResult['applied'], true);
    final original = await database.query('documents', where: 'id=1', limit: 1);
    expect(original.single['status'], 'cancelled');
    expect(await database.query('stock_movements'), hasLength(2));
    final reversalMovements = await database.query(
      'stock_movements', where: "direction='OUT'", limit: 1,
    );
    expect(reversalMovements.single['stock_location_id'], 1);
  });

  test('missing product rolls back the entire document draft and leaves inbox received', () async {
    const documentUid = 'cccccccccccccccccccccccccccccccc';
    const lineUid = 'dddddddddddddddddddddddddddddddd';
    final value = await envelope(
      type: 'document.draft_created',
      payload: {
        'document_uid': documentUid,
        'document_no': 'RC-MISSING-PRODUCT',
        'kind': 'receipt',
        'document_type': 'standard',
        'status': 'draft',
        'party_type': null,
        'party_sync_uid': null,
        'party_name_snapshot': null,
        'notes': null,
        'reference_document_uid': null,
        'stock_location_code': 'COMMERCIAL_MAIN',
        'created_by_username': 'alice',
        'created_at': '2026-12-31T10:00:00.000Z',
        'delivery_status': 'not_ready',
        'lines': [
          {
            'line_uid': lineUid,
            'product_sync_uid': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
            'product_name_snapshot': 'Missing',
            'product_unit_sync_uid': 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
            'unit_name_snapshot': 'piece',
            'entered_quantity': 1,
            'factor_to_base_snapshot': 1,
            'base_quantity': 1,
            'unit_price_minor': 100,
            'packaging_note': null,
            'reference_document_line_uid': null,
            'created_at': '2026-12-31T10:00:00.000Z',
            'expiry_splits': [],
          },
        ],
        'stock_movements': [],
      },
    );

    await expectLater(
      database.transaction((txn) => applier.apply(
        transaction: txn, envelope: value, authenticatedActorId: actorId,
      )),
      throwsStateError,
    );
    expect(await database.rawQuery('SELECT * FROM documents'), hasLength(0));
    expect(await database.rawQuery('SELECT * FROM document_lines'), hasLength(0));
    final inboxRows = await database.query('sync_transaction_inbox');
    expect(inboxRows.single['status'], 'received');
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
    expect(await database.rawQuery('SELECT * FROM customer_payments'), hasLength(0));
    expect(await database.rawQuery('SELECT * FROM cashbox_transactions'), hasLength(0));
  });
}
