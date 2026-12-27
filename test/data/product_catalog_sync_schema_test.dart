import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:naeemsoft_wms/data/product_catalog_sync_schema.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('backfills stable catalog identities and logs approved catalog changes', () async {
    final db = await openDatabase(
      inMemoryDatabasePath,
      version: 1,
      options: OpenDatabaseOptions(
        onCreate: (db, version) async {
          await db.execute("""
            CREATE TABLE products (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              code TEXT UNIQUE,
              name TEXT NOT NULL,
              category TEXT,
              base_unit_name TEXT NOT NULL,
              tracking_mode TEXT NOT NULL DEFAULT 'count',
              purchase_price_minor INTEGER NOT NULL DEFAULT 0,
              issue_price_minor INTEGER NOT NULL DEFAULT 0,
              min_stock_base REAL NOT NULL DEFAULT 0,
              is_active INTEGER NOT NULL DEFAULT 1,
              approval_status TEXT NOT NULL DEFAULT 'approved',
              updated_at TEXT NOT NULL,
              created_at TEXT NOT NULL
            )
          """);
          await db.execute("""
            CREATE TABLE product_units (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              product_id INTEGER NOT NULL,
              unit_name TEXT NOT NULL,
              factor_to_base REAL NOT NULL,
              sort_order INTEGER NOT NULL DEFAULT 0,
              sale_price_minor INTEGER NOT NULL DEFAULT 0,
              is_purchase_unit INTEGER NOT NULL DEFAULT 0,
              is_active INTEGER NOT NULL DEFAULT 1,
              created_at TEXT NOT NULL
            )
          """);
          await db.insert('products', {
            'code': 'P-001',
            'name': 'Legacy product',
            'base_unit_name': 'piece',
            'is_active': 1,
            'approval_status': 'approved',
            'created_at': '2026-01-01T00:00:00Z',
            'updated_at': '2026-01-01T00:00:00Z',
          });
          await db.insert('product_units', {
            'product_id': 1,
            'unit_name': 'piece',
            'factor_to_base': 1,
            'is_purchase_unit': 1,
            'created_at': '2026-01-01T00:00:00Z',
          });
        },
      ),
    );

    addTearDown(() => db.close());

    await createProductCatalogSyncSchema(db);

    final product = (await db.query('products')).single;
    final unit = (await db.query('product_units')).single;
    expect(product['sync_uid'], isA<String>());
    expect((product['sync_uid'] as String).length, 32);
    expect(unit['sync_uid'], isA<String>());
    expect((unit['sync_uid'] as String).length, 32);

    // The initial pending/approved state is not replayed as a fake edit.
    expect(await db.query('sync_catalog_changes'), isEmpty);

    await db.update('products', {
      'approval_status': 'approved',
      'is_active': 1,
      'updated_at': '2026-01-02T00:00:00Z',
    }, where: 'id=1');

    var changes = await db.query('sync_catalog_changes');
    expect(changes, hasLength(1));
    expect(changes.single['entity_type'], 'product');
    expect(changes.single['entity_sync_uid'], product['sync_uid']);
    expect(changes.single['change_type'], 'upsert');

    await db.update('product_units', {
      'sale_price_minor': 2500,
    }, where: 'id=1');

    changes = await db.query('sync_catalog_changes', orderBy: 'sequence');
    expect(changes, hasLength(2));
    expect(changes.last['entity_type'], 'product_unit');
    expect(changes.last['entity_sync_uid'], unit['sync_uid']);
    expect(changes.last['product_sync_uid'], product['sync_uid']);
  });

  test('new products and units receive identities automatically', () async {
    final db = await openDatabase(
      inMemoryDatabasePath,
      version: 1,
      options: OpenDatabaseOptions(
        onCreate: (db, version) async {
          await db.execute("""
            CREATE TABLE products (
              id INTEGER PRIMARY KEY AUTOINCREMENT, code TEXT, name TEXT NOT NULL,
              category TEXT, base_unit_name TEXT NOT NULL,
              tracking_mode TEXT NOT NULL DEFAULT 'count',
              purchase_price_minor INTEGER NOT NULL DEFAULT 0,
              issue_price_minor INTEGER NOT NULL DEFAULT 0,
              min_stock_base REAL NOT NULL DEFAULT 0,
              is_active INTEGER NOT NULL DEFAULT 0,
              approval_status TEXT NOT NULL DEFAULT 'pending',
              updated_at TEXT NOT NULL, created_at TEXT NOT NULL
            )
          """);
          await db.execute("""
            CREATE TABLE product_units (
              id INTEGER PRIMARY KEY AUTOINCREMENT, product_id INTEGER NOT NULL,
              unit_name TEXT NOT NULL, factor_to_base REAL NOT NULL,
              sort_order INTEGER NOT NULL DEFAULT 0,
              sale_price_minor INTEGER NOT NULL DEFAULT 0,
              is_purchase_unit INTEGER NOT NULL DEFAULT 0,
              is_active INTEGER NOT NULL DEFAULT 1, created_at TEXT NOT NULL
            )
          """);
        },
      ),
    );
    addTearDown(() => db.close());

    await createProductCatalogSyncSchema(db);
    final productId = await db.insert('products', {
      'name': 'New product',
      'base_unit_name': 'piece',
      'is_active': 0,
      'approval_status': 'pending',
      'created_at': '2026-01-01T00:00:00Z',
      'updated_at': '2026-01-01T00:00:00Z',
    });
    await db.insert('product_units', {
      'product_id': productId,
      'unit_name': 'piece',
      'factor_to_base': 1,
      'created_at': '2026-01-01T00:00:00Z',
    });

    final product = (await db.query('products')).single;
    final unit = (await db.query('product_units')).single;
    expect(product['sync_uid'], isNotNull);
    expect(unit['sync_uid'], isNotNull);
    expect(await db.query('sync_catalog_changes'), isEmpty);
  });
}
