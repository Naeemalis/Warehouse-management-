import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:naeemsoft_wms/data/document_transaction_snapshot.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database database;
  const builder = DocumentTransactionSnapshotBuilder();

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
          await db.execute('''CREATE TABLE sync_entity_identity (
            entity_type TEXT NOT NULL,
            origin_device_id TEXT NOT NULL,
            local_id TEXT NOT NULL,
            sync_uid TEXT NOT NULL UNIQUE,
            central_id TEXT,
            created_at TEXT NOT NULL,
            PRIMARY KEY(entity_type,origin_device_id,local_id)
          )''');
          await db.execute('''CREATE TABLE documents (
            id INTEGER PRIMARY KEY, document_no TEXT, kind TEXT,
            document_type TEXT, status TEXT, party_type TEXT, party_id INTEGER,
            party_name_snapshot TEXT, notes TEXT, reference_document_id INTEGER,
            stock_location_id INTEGER, created_by INTEGER, created_at TEXT,
            submitted_at TEXT, approved_by INTEGER, approved_at TEXT,
            rejection_reason TEXT, delivery_status TEXT, delivered_by INTEGER,
            delivered_at TEXT, recipient_name TEXT, recipient_signature_note TEXT
          )''');
          await db.execute('CREATE TABLE suppliers (id INTEGER PRIMARY KEY, sync_uid TEXT, name TEXT)');
          await db.execute('CREATE TABLE customers (id INTEGER PRIMARY KEY, sync_uid TEXT, name TEXT)');
          await db.execute('CREATE TABLE products (id INTEGER PRIMARY KEY, sync_uid TEXT)');
          await db.execute('''CREATE TABLE product_units (
            id INTEGER PRIMARY KEY, product_id INTEGER, unit_name TEXT, sync_uid TEXT
          )''');
          await db.execute('CREATE TABLE stock_locations (id INTEGER PRIMARY KEY, code TEXT)');
          await db.execute('CREATE TABLE users (id INTEGER PRIMARY KEY, username TEXT)');
          await db.execute('''CREATE TABLE document_lines (
            id INTEGER PRIMARY KEY, document_id INTEGER, product_id INTEGER,
            product_name_snapshot TEXT, unit_name_snapshot TEXT,
            entered_quantity REAL, factor_to_base_snapshot REAL, base_quantity REAL,
            unit_price_minor INTEGER, packaging_note TEXT,
            reference_document_line_id INTEGER, created_at TEXT
          )''');
          await db.execute('''CREATE TABLE document_line_expiry_splits (
            id INTEGER PRIMARY KEY, document_line_id INTEGER, expiry_date TEXT,
            entered_quantity REAL, unit_name_snapshot TEXT,
            factor_to_base_snapshot REAL, quantity_base REAL, created_at TEXT
          )''');
          await db.execute('''CREATE TABLE stock_movements (
            id INTEGER PRIMARY KEY, document_id INTEGER, document_line_id INTEGER,
            product_id INTEGER, direction TEXT, quantity_base REAL,
            created_by INTEGER, created_at TEXT
          )''');
          await db.execute('''CREATE TABLE stock_batches (
            id INTEGER PRIMARY KEY, product_id INTEGER, receipt_document_id INTEGER,
            receipt_document_line_id INTEGER, expiry_date TEXT,
            received_quantity_base REAL, received_quantity REAL,
            unit_name_snapshot TEXT, factor_to_base_snapshot REAL, created_at TEXT
          )''');
          await db.execute('''CREATE TABLE stock_movement_allocations (
            id INTEGER PRIMARY KEY, stock_movement_id INTEGER, batch_id INTEGER,
            quantity_base REAL, entered_quantity REAL, unit_name_snapshot TEXT,
            factor_to_base_snapshot REAL
          )''');
          await db.execute('''CREATE TABLE approval_history (
            id INTEGER PRIMARY KEY, document_id INTEGER, action TEXT,
            actor_id INTEGER, actor_name_snapshot TEXT, notes TEXT, created_at TEXT
          )''');

          await db.insert('suppliers', {'id': 3, 'sync_uid': 'sup-00112233445566778899aabbccddeeff', 'name': 'Supplier'});
          await db.insert('products', {'id': 7, 'sync_uid': '00112233445566778899aabbccddeeff'});
          await db.insert('product_units', {'id': 9, 'product_id': 7, 'unit_name': 'carton', 'sync_uid': 'ffeeddccbbaa99887766554433221100'});
          await db.insert('stock_locations', {'id': 2, 'code': 'COMMERCIAL_MAIN'});
          await db.insert('users', {'id': 5, 'username': 'cashier'});
          await db.insert('documents', {
            'id': 41, 'document_no': 'RCV-41', 'kind': 'receipt',
            'document_type': 'standard', 'status': 'draft',
            'party_type': 'supplier', 'party_id': 3,
            'party_name_snapshot': 'Supplier', 'stock_location_id': 2,
            'created_by': 5, 'created_at': '2026-12-31T10:00:00Z',
            'delivery_status': 'not_ready',
          });
          await db.insert('document_lines', {
            'id': 51, 'document_id': 41, 'product_id': 7,
            'product_name_snapshot': 'Product', 'unit_name_snapshot': 'carton',
            'entered_quantity': 2.0, 'factor_to_base_snapshot': 12.0,
            'base_quantity': 24.0, 'unit_price_minor': 1200,
            'created_at': '2026-12-31T10:00:00Z',
          });
          await db.insert('document_line_expiry_splits', {
            'id': 61, 'document_line_id': 51, 'expiry_date': '2027-12-31',
            'entered_quantity': 2.0, 'unit_name_snapshot': 'carton',
            'factor_to_base_snapshot': 12.0, 'quantity_base': 24.0,
            'created_at': '2026-12-31T10:00:00Z',
          });
        },
      ),
    );
  });

  tearDown(() async => database.close());

  test('exports document, line and expiry identities without local integer FKs', () async {
    late Map<String, Object?> first;
    await database.transaction((txn) async {
      first = await builder.build(
        transaction: txn,
        documentId: 41,
        originDeviceId: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      );
    });

    expect(first['document_uid'], isA<String>());
    expect(first['party_sync_uid'], 'sup-00112233445566778899aabbccddeeff');
    expect(first['stock_location_code'], 'COMMERCIAL_MAIN');
    final lines = first['lines'] as List;
    final line = lines.single as Map;
    expect(line['line_uid'], isA<String>());
    expect(line['product_sync_uid'], '00112233445566778899aabbccddeeff');
    expect(line['product_unit_sync_uid'], 'ffeeddccbbaa99887766554433221100');
    expect(line.containsKey('product_id'), isFalse);
    expect(line.containsKey('document_id'), isFalse);
    final splits = line['expiry_splits'] as List;
    expect(splits.single['split_uid'], isA<String>());
    expect(splits.single.containsKey('document_line_id'), isFalse);
  });

  test('preserves an existing remote-origin identity on a later export', () async {
    const originA = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    const originB = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    late String firstUid;
    late String secondUid;

    await database.transaction((txn) async {
      firstUid = (await builder.build(
        transaction: txn, documentId: 41, originDeviceId: originA,
      ))['document_uid'] as String;
    });
    await database.transaction((txn) async {
      secondUid = (await builder.build(
        transaction: txn, documentId: 41, originDeviceId: originB,
      ))['document_uid'] as String;
    });

    expect(secondUid, firstUid);
    final mappings = await database.query(
      'sync_entity_identity',
      where: 'entity_type=? AND local_id=?',
      whereArgs: ['document', '41'],
    );
    expect(mappings, hasLength(1));
  });
}
