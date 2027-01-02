import 'dart:io';

import '../domain/unit_conversion.dart';
import 'market_analytics_schema.dart';
import 'hr_schema.dart';
import 'accounting_schema.dart';
import 'stocktake_schema.dart';
import 'device_sync_schema.dart';
import 'device_identity.dart';
import 'document_transaction_snapshot.dart';
import 'sync_transaction_envelope.dart';
import 'sync_entity_identity_store.dart';
import 'transaction_sync_schema.dart';
import 'product_catalog_sync_schema.dart';
import 'opening_stock_schema.dart';
import 'supply_chain_schema.dart';
import 'manufacturing_schema.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'replica_change_log_schema.dart';

class WmsDatabase {
  WmsDatabase._();
  static final WmsDatabase instance = WmsDatabase._();
  Database? _database;
  static bool _platformFactoryInitialized = false;

  /// Installs the desktop SQLite implementation before any database access.
  static Future<void> initializePlatformDatabase() async {
    if (_platformFactoryInitialized) return;
    if (Platform.isWindows) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    }
    _platformFactoryInitialized = true;
  }

  /// Checks for an existing business database without opening or creating it.
  static Future<bool> databaseFileExists() async {
    final root = await databaseDirectoryPath();
    return File(p.join(root, 'naeemsoft_wms.db')).exists();
  }

  /// Returns a stable per-user database directory on each supported platform.
  static Future<String> databaseDirectoryPath() async {
    await initializePlatformDatabase();
    if (Platform.isWindows) {
      final appData = Platform.environment['APPDATA'] ??
          Platform.environment['LOCALAPPDATA'];
      if (appData == null || appData.isEmpty) {
        throw StateError('Windows user AppData directory is unavailable.');
      }
      final directory = Directory(p.join(appData, 'NaeemSoft', 'WMS', 'database'));
      await directory.create(recursive: true);
      return directory.path;
    }
    return getDatabasesPath();
  }

  Future<Database> get database async {
    if (_database != null) return _database!;
    final root = await databaseDirectoryPath();
    _database = await openDatabase(
      p.join(root, 'naeemsoft_wms.db'),
      version: 53,
      onCreate: _createSchema,
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute('''CREATE TABLE customer_payments (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            customer_id INTEGER NOT NULL REFERENCES customers(id) ON DELETE RESTRICT,
            amount_minor INTEGER NOT NULL CHECK(amount_minor > 0),
            payment_date TEXT NOT NULL,
            payment_method TEXT NOT NULL DEFAULT 'cash',
            reference_no TEXT, notes TEXT,
            created_by INTEGER, created_at TEXT NOT NULL
          )''');
          await db.execute('CREATE INDEX idx_customer_payments_customer_date ON customer_payments(customer_id, payment_date)');
        }
        if (oldVersion < 3) {
          await _createExpiryTraceabilitySchema(db);
          final incoming = await db.rawQuery("""
            SELECT m.id movement_id,m.document_id,m.product_id,m.quantity_base,m.created_at,
              l.id line_id,l.entered_quantity,l.unit_name_snapshot,l.factor_to_base_snapshot
            FROM stock_movements m JOIN document_lines l ON l.id=m.document_line_id
            WHERE m.direction='IN' ORDER BY m.created_at,m.id
          """);
          for (final r in incoming) {
            final batchId=await db.insert('stock_batches',{
              'product_id':r['product_id'],'receipt_document_id':r['document_id'],
              'receipt_document_line_id':r['line_id'],'expiry_date':null,
              'received_quantity_base':r['quantity_base'],'received_quantity':r['entered_quantity'],
              'unit_name_snapshot':r['unit_name_snapshot'],'factor_to_base_snapshot':r['factor_to_base_snapshot'],
              'created_at':r['created_at'],
            });
            await db.insert('stock_movement_allocations',{
              'stock_movement_id':r['movement_id'],'batch_id':batchId,
              'quantity_base':r['quantity_base'],'entered_quantity':r['entered_quantity'],
              'unit_name_snapshot':r['unit_name_snapshot'],'factor_to_base_snapshot':r['factor_to_base_snapshot'],
            });
          }
          final outgoing=await db.rawQuery("""
            SELECT m.id movement_id,m.product_id,m.quantity_base,m.created_at,
              l.unit_name_snapshot,l.factor_to_base_snapshot
            FROM stock_movements m JOIN document_lines l ON l.id=m.document_line_id
            WHERE m.direction='OUT' ORDER BY m.created_at,m.id
          """);
          for(final m in outgoing){
            var remaining=(m['quantity_base'] as num).toDouble();
            final batches=await db.rawQuery("""
              SELECT b.*,b.received_quantity_base-COALESCE((
                SELECT SUM(CASE WHEN sm.direction='OUT' THEN a.quantity_base WHEN sm.direction='IN' AND sd.kind IN ('return_in','adjustment') THEN -a.quantity_base ELSE 0 END) FROM stock_movement_allocations a
                JOIN stock_movements sm ON sm.id=a.stock_movement_id
                JOIN documents sd ON sd.id=sm.document_id
                WHERE a.batch_id=b.id
              ),0) available_base
              FROM stock_batches b WHERE b.product_id=? ORDER BY b.created_at,b.id
            """,[m['product_id']]);
            for(final b in batches){
              if(remaining<=0.000001) break;
              final available=(b['available_base'] as num).toDouble();
              if(available<=0) continue;
              final take=available<remaining?available:remaining;
              final factor=(m['factor_to_base_snapshot'] as num).toDouble();
              await db.insert('stock_movement_allocations',{
                'stock_movement_id':m['movement_id'],'batch_id':b['id'],
                'quantity_base':take,'entered_quantity':take/factor,
                'unit_name_snapshot':m['unit_name_snapshot'],'factor_to_base_snapshot':factor,
              });
              remaining-=take;
            }
          }
        }
        if (oldVersion < 5) {
          await db.execute('''CREATE TABLE supplier_payments (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            supplier_id INTEGER NOT NULL REFERENCES suppliers(id) ON DELETE RESTRICT,
            amount_minor INTEGER NOT NULL CHECK(amount_minor > 0),
            payment_date TEXT NOT NULL,
            payment_method TEXT NOT NULL DEFAULT 'cash',
            reference_no TEXT, notes TEXT,
            created_by INTEGER, created_at TEXT NOT NULL
          )''');
          await db.execute('CREATE INDEX idx_supplier_payments_supplier_date ON supplier_payments(supplier_id, payment_date)');
        }
        if (oldVersion < 8) {
          await _createAccessControlSchema(db);
        }
        if (oldVersion < 10) {
          await db.execute("ALTER TABLE documents ADD COLUMN document_type TEXT NOT NULL DEFAULT 'standard'");
        }
        if (oldVersion < 11) {
          await createMarketAnalyticsSchema(db);
        }
        if (oldVersion < 12) {
          await _createUserSessionSchema(db);
        }
        if (oldVersion < 13) {
          await createLandedCostSchema(db);
        }
        if (oldVersion < 14) {
          await db.execute('''CREATE TABLE IF NOT EXISTS product_aliases (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE,
            alias TEXT NOT NULL COLLATE NOCASE,
            created_at TEXT NOT NULL,
            UNIQUE(product_id, alias)
          )''');
          await db.execute('CREATE INDEX IF NOT EXISTS idx_product_aliases_alias ON product_aliases(alias COLLATE NOCASE)');
        }
        if (oldVersion == 8) {
          await db.execute("ALTER TABLE users ADD COLUMN password_salt TEXT NOT NULL DEFAULT ''");
        }
        if (oldVersion < 7) {
          await db.execute("ALTER TABLE documents ADD COLUMN reference_document_id INTEGER REFERENCES documents(id) ON DELETE RESTRICT");
          await db.execute("ALTER TABLE document_lines ADD COLUMN reference_document_line_id INTEGER REFERENCES document_lines(id) ON DELETE RESTRICT");
          await db.execute("CREATE INDEX idx_document_lines_reference ON document_lines(reference_document_line_id)");
        }
        if (oldVersion < 6) {
          await db.execute("ALTER TABLE product_units ADD COLUMN is_purchase_unit INTEGER NOT NULL DEFAULT 0");
          await db.execute("""
            UPDATE product_units SET is_purchase_unit = 1
            WHERE id IN (
              SELECT pu.id FROM product_units pu
              WHERE pu.id = (
                SELECT pu2.id FROM product_units pu2
                WHERE pu2.product_id=pu.product_id
                ORDER BY pu2.factor_to_base DESC, pu2.sort_order DESC, pu2.id DESC LIMIT 1
              )
            )
          """);
          await db.execute("CREATE UNIQUE INDEX idx_product_single_purchase_unit ON product_units(product_id) WHERE is_purchase_unit=1");
        }
        if (oldVersion < 4) {
          await db.execute("ALTER TABLE product_units ADD COLUMN sale_price_minor INTEGER NOT NULL DEFAULT 0");
          await db.execute("""
            UPDATE product_units
            SET sale_price_minor = COALESCE(
              (SELECT issue_price_minor FROM products WHERE products.id = product_units.product_id), 0
            )
          """);
        }
        if (oldVersion < 15) {
          // Previous releases stored monetary values as cents (x100).
          // The new canonical storage uses thousandths (x1000) so all
          // currencies from 0 to 3 decimal places retain exact precision.
          const moneyColumns = <String, List<String>>{
            'products': ['purchase_price_minor', 'issue_price_minor'],
            'product_units': ['sale_price_minor'],
            'document_lines': ['unit_price_minor'],
            'customer_payments': ['amount_minor'],
            'supplier_payments': ['amount_minor'],
            'supplier_product_terms': ['quoted_unit_cost_minor'],
            'competitor_price_observations': ['observed_price_minor'],
            'market_demand_observations': ['estimated_sales_value_minor'],
            'market_size_estimates': ['total_market_sales_value_minor'],
            'growth_opportunities': ['estimated_gross_margin_minor', 'estimated_investment_minor'],
            'market_decisions': ['budget_minor'],
            'landed_cost_items': ['supplier_unit_cost_minor'],
            'landed_cost_charges': ['amount_minor'],
          };
          for (final entry in moneyColumns.entries) {
            final tables = await db.rawQuery(
              "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
              [entry.key],
            );
            if (tables.isEmpty) continue;
            final columns = await db.rawQuery('PRAGMA table_info(${entry.key})');
            final available = columns.map((c) => c['name'] as String).toSet();
            for (final column in entry.value) {
              if (available.contains(column)) {
                await db.execute(
                  'UPDATE ${entry.key} SET ${column}=CAST(ROUND(${column} * 10) AS INTEGER) WHERE ${column} IS NOT NULL',
                );
              }
            }
          }
          await db.insert('app_settings', {
            'setting_key': 'money_storage_scale',
            'setting_value': '1000',
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        if (oldVersion < 16) {
          await createHrSchema(db);
        }
        if (oldVersion < 17) {
          final leaveColumns = await db.rawQuery('PRAGMA table_info(hr_leaves)');
          if (!leaveColumns.any((column) => column['name'] == 'created_by')) {
            await db.execute('ALTER TABLE hr_leaves ADD COLUMN created_by INTEGER');
          }
        }
        if (oldVersion < 18) {
          await createStocktakeSchema(db);
        }
        if (oldVersion < 19) {
          await createHrSchema(db); // Adds cashbox.manage permission idempotently.
        }
        if (oldVersion < 20) {
          await createHrSchema(db); // Installs cashbox sync triggers for party cash payments.
        }
        if (oldVersion < 21) {
          await createDeviceSyncSchema(db);
        }
        if (oldVersion < 22) {
          await createOpeningStockSchema(db);
        }
        if (oldVersion < 23) {
          await db.insert('permissions', {
            'permission_key':'stock.opening',
            'label_ar':'إدخال واعتماد مخزون أول المدة',
            'module':'المخزون',
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
        }
        if (oldVersion < 24) {
          await db.execute("ALTER TABLE hr_attendance_events ADD COLUMN signature_data TEXT NOT NULL DEFAULT '[]'");
        }
        if (oldVersion < 25) {
          await createSupplyChainSchema(db);
        }
        if (oldVersion < 26) {
          await db.execute("ALTER TABLE products ADD COLUMN approval_status TEXT NOT NULL DEFAULT 'approved'");
          await db.execute("ALTER TABLE products ADD COLUMN approved_by INTEGER");
          await db.execute("ALTER TABLE products ADD COLUMN approved_at TEXT");
          await db.execute("ALTER TABLE products ADD COLUMN rejection_reason TEXT");
          await db.execute("CREATE INDEX IF NOT EXISTS idx_products_approval_status ON products(approval_status, is_active)");
        }
        if (oldVersion < 27) {
          await _createStockLocationSchema(db);
        }
        if (oldVersion < 28) {
          await createManufacturingSchema(db);
        }
        if (oldVersion < 29) {
          await createManufacturingSchema(db);
        }
        if (oldVersion < 30) {
          await db.execute('ALTER TABLE hr_advances ADD COLUMN installment_minor INTEGER NOT NULL DEFAULT 0');
        }
        if (oldVersion < 31) {
          await createTransactionSyncSchema(db);
        }
        if (oldVersion < 33) {
          await createTransactionSyncSchema(db);
        }
        if (oldVersion < 34) {
          await createTransactionSyncSchema(db);
        }
        if (oldVersion < 35) {
          await createTransactionSyncSchema(db);
        }
        if (oldVersion < 36) {
          final userColumns = await db.rawQuery('PRAGMA table_info(users)');
          final hasPrimaryColumn = userColumns.any(
            (column) => column['name'] == 'is_primary_admin',
          );
          if (!hasPrimaryColumn) {
            await db.execute(
              "ALTER TABLE users ADD COLUMN is_primary_admin INTEGER NOT NULL DEFAULT 0 CHECK(is_primary_admin IN (0,1))"
            );
          }
          final existingPrimary = await db.rawQuery(
            'SELECT id FROM users WHERE is_primary_admin=1 LIMIT 1'
          );
          if (existingPrimary.isEmpty) {
            await db.execute("""
              UPDATE users SET is_primary_admin=1
              WHERE id=(SELECT id FROM users ORDER BY created_at ASC,id ASC LIMIT 1)
            """);
          }
          await db.execute(
            'CREATE UNIQUE INDEX IF NOT EXISTS idx_users_single_primary_admin ON users(is_primary_admin) WHERE is_primary_admin=1'
          );
        }
        if (oldVersion < 32) {
          await db.execute('CREATE INDEX IF NOT EXISTS idx_documents_report_date ON documents(status,kind,approved_at)');
          await db.execute('CREATE INDEX IF NOT EXISTS idx_documents_reference_status_kind ON documents(reference_document_id,status,kind)');
        }
        if (oldVersion < 38) {
          // Ensure party dimensions exist before accounting schema indexes use them.
          final journalTable=await db.rawQuery(
            "SELECT name FROM sqlite_master WHERE type='table' AND name='accounting_journal_lines'");
          if(journalTable.isNotEmpty) {
            final journalColumns=await db.rawQuery('PRAGMA table_info(accounting_journal_lines)');
            if(!journalColumns.any((row)=>row['name']=='party_type')) {
              await db.execute("ALTER TABLE accounting_journal_lines ADD COLUMN party_type TEXT CHECK(party_type IN ('customer','supplier'))");
            }
            if(!journalColumns.any((row)=>row['name']=='party_id')) {
              await db.execute('ALTER TABLE accounting_journal_lines ADD COLUMN party_id INTEGER');
            }
          }
          await createAccountingSchema(db);
        }
        if (oldVersion < 39) {
          // Preserve existing journal history while adding party dimensions.
          final journalColumns = await db.rawQuery('PRAGMA table_info(accounting_journal_lines)');
          if (!journalColumns.any((row) => row['name'] == 'party_type')) {
            await db.execute("ALTER TABLE accounting_journal_lines ADD COLUMN party_type TEXT CHECK(party_type IN ('customer','supplier'))");
          }
          if (!journalColumns.any((row) => row['name'] == 'party_id')) {
            await db.execute('ALTER TABLE accounting_journal_lines ADD COLUMN party_id INTEGER');
          }
          await createAccountingSchema(db);
        }
        if (oldVersion < 40) {
          await createAccountingSchema(db);
          await db.execute("CREATE UNIQUE INDEX IF NOT EXISTS ux_accounting_inventory_writeoff_source ON accounting_journals(source_type,source_id) WHERE source_type='inventory_write_off' AND source_id IS NOT NULL");
        }
        if (oldVersion < 41) {
          // Extend condition types while preserving all existing audit events.
          await db.execute('''CREATE TABLE hr_inventory_condition_events_v41 (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
            batch_id INTEGER REFERENCES stock_batches(id) ON DELETE RESTRICT,
            condition_type TEXT NOT NULL CHECK(condition_type IN ('damaged','waste','stagnant','expired','near_expiry','good')),
            quantity_base REAL NOT NULL CHECK(quantity_base > 0),
            action TEXT NOT NULL CHECK(action IN ('flag','write_off','restore')),
            reason TEXT,
            approved_by INTEGER,
            approved_at TEXT,
            created_by INTEGER,
            created_at TEXT NOT NULL
          )''');
          await db.execute('''INSERT INTO hr_inventory_condition_events_v41
            (id,product_id,batch_id,condition_type,quantity_base,action,reason,approved_by,approved_at,created_by,created_at)
            SELECT id,product_id,batch_id,condition_type,quantity_base,action,reason,approved_by,approved_at,created_by,created_at
            FROM hr_inventory_condition_events''');
          await db.execute('DROP TABLE hr_inventory_condition_events');
          await db.execute('ALTER TABLE hr_inventory_condition_events_v41 RENAME TO hr_inventory_condition_events');
        }
        if (oldVersion < 43) {
          final stocktakeColumns = await db.rawQuery('PRAGMA table_info(stocktake_lines)');
          if (!stocktakeColumns.any((column) => column['name'] == 'counted_movement_id_snapshot')) {
            await db.execute('ALTER TABLE stocktake_lines ADD COLUMN counted_movement_id_snapshot INTEGER');
          }
          // Existing counts predate movement snapshots and cannot be proven current.
          // Require a fresh count for each item in every still-open session.
          await db.execute("""
            UPDATE stocktake_lines
            SET counted_quantity_base=NULL, variance_quantity_base=NULL,
                counted_by=NULL, counted_at=NULL, counted_movement_id_snapshot=NULL
            WHERE session_id IN (SELECT id FROM stocktake_sessions WHERE status='draft')
          """);
        }

        if (oldVersion < 42) {
          await createStocktakeSchema(db);
          await createAccountingSchema(db);
        }
        if (oldVersion < 44) {
          await createStocktakeSchema(db);
          // Earlier unapproved reviews stored only rounded aggregate costs.
          // Invalidate them so the user reviews fresh source-batch allocations.
          final openReviews = await db.query(
            'stocktake_adjustment_reviews',
            columns: ['id'],
            where: "status='reviewed'",
          );
          for (final review in openReviews) {
            await db.delete(
              'stocktake_adjustment_review_lines',
              where: 'review_id=?',
              whereArgs: [review['id']],
            );
            await db.delete(
              'stocktake_adjustment_reviews',
              where: 'id=?',
              whereArgs: [review['id']],
            );
          }
        }
        if (oldVersion < 45) {
          final columns = await db.rawQuery('PRAGMA table_info(customer_payments)');
          if (!columns.any((row) => row['name'] == 'due_month')) {
            await db.execute('ALTER TABLE customer_payments ADD COLUMN due_month TEXT');
          }
        }
        if (oldVersion < 46) {
          await createProductCatalogSyncSchema(db);
        }
        if (oldVersion < 47) {
          await createReplicaChangeLogSchema(db);
        }
        if (oldVersion < 48) {
          await createDeviceSyncSchema(db);
        }
        if (oldVersion < 49) {
          await db.insert('permissions', {
            'permission_key': 'products.manage',
            'label_ar': 'إدارة المنتجات',
            'module': 'المنتجات',
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
        }
        if (oldVersion < 50) {
          await db.execute('''CREATE TABLE IF NOT EXISTS sync_request_idempotency (
            device_id TEXT NOT NULL,
            idempotency_key TEXT NOT NULL,
            actor_user_id INTEGER NOT NULL,
            request_fingerprint TEXT NOT NULL DEFAULT '',
            response_json TEXT NOT NULL,
            created_at TEXT NOT NULL,
            PRIMARY KEY(device_id,idempotency_key)
          )''');
        }
        if (oldVersion < 51) {
          final columns = await db.rawQuery('PRAGMA table_info(sync_request_idempotency)');
          if (!columns.any((row) => row['name'] == 'request_fingerprint')) {
            await db.execute("ALTER TABLE sync_request_idempotency ADD COLUMN request_fingerprint TEXT NOT NULL DEFAULT ''");
          }
        }
        if (oldVersion < 53) {
          await _createPartySyncIdentitySchema(db);
        }

        if (oldVersion < 52) {
          await db.insert('permissions', {
            'permission_key': 'documents.view',
            'label_ar': 'عرض المستندات وحركاتها',
            'module': 'المستندات',
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
        }

      },
      onConfigure: (db) async { await db.execute('PRAGMA foreign_keys = ON'); },
    );
    return _database!;
  }

  // Adds explicit stock locations while preserving every legacy balance in the
  // original commercial warehouse. Batch allocations remain the source of truth
  // for multi-location issues and returns.
  Future<void> _createStockLocationSchema(DatabaseExecutor db) async {
    await db.execute('''CREATE TABLE IF NOT EXISTS stock_locations (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      code TEXT NOT NULL UNIQUE,
      name TEXT NOT NULL,
      location_type TEXT NOT NULL CHECK(location_type IN ('commercial','factory')),
      is_active INTEGER NOT NULL DEFAULT 1 CHECK(is_active IN (0,1)),
      created_at TEXT NOT NULL
    )''');
    final now = DateTime.now().toIso8601String();
    await db.insert('stock_locations', {
      'code':'COMMERCIAL_MAIN',
      'name':'Commercial warehouse',
      'location_type':'commercial',
      'is_active':1,
      'created_at':now,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    await db.insert('stock_locations', {
      'code':'FACTORY_MAIN',
      'name':'Factory warehouse',
      'location_type':'factory',
      'is_active':1,
      'created_at':now,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);

    Future<void> addColumnIfMissing(String table, String column, String ddl) async {
      final columns = await db.rawQuery('PRAGMA table_info($table)');
      if (!columns.any((row) => row['name'] == column)) {
        await db.execute('ALTER TABLE $table ADD COLUMN $ddl');
      }
    }

    await addColumnIfMissing('documents','stock_location_id',
      'stock_location_id INTEGER REFERENCES stock_locations(id) ON DELETE RESTRICT');
    await addColumnIfMissing('stock_movements','stock_location_id',
      'stock_location_id INTEGER REFERENCES stock_locations(id) ON DELETE RESTRICT');
    await addColumnIfMissing('stock_batches','stock_location_id',
      'stock_location_id INTEGER REFERENCES stock_locations(id) ON DELETE RESTRICT');

    final commercial = await db.query('stock_locations',
      columns:['id'], where:'code=?', whereArgs:['COMMERCIAL_MAIN'], limit:1);
    if (commercial.isEmpty) throw StateError('Default commercial stock location was not created');
    final commercialId = commercial.first['id'] as int;
    await db.update('documents', {'stock_location_id':commercialId},
      where:'stock_location_id IS NULL');
    await db.update('stock_movements', {'stock_location_id':commercialId},
      where:"stock_location_id IS NULL AND direction='IN'");
    await db.update('stock_batches', {'stock_location_id':commercialId},
      where:'stock_location_id IS NULL');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_documents_stock_location ON documents(stock_location_id)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_movements_stock_location ON stock_movements(stock_location_id)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_batches_stock_location_product ON stock_batches(stock_location_id,product_id)');
  }

  Future<List<Map<String,Object?>>> listStockLocations() async {
    final db = await database;
    return db.query('stock_locations',
      where:'is_active=1', orderBy:"CASE location_type WHEN 'commercial' THEN 0 ELSE 1 END,name COLLATE NOCASE");
  }

  Future<Map<int,double>> getProductStockByLocation(int productId) async {
    final db = await database;
    final rows = await db.rawQuery("""
      SELECT b.stock_location_id,
        SUM(b.received_quantity_base-COALESCE((
          SELECT SUM(CASE WHEN m.direction='OUT' THEN a.quantity_base
            WHEN m.direction='IN' AND d.kind IN ('return_in','adjustment') THEN -a.quantity_base
            ELSE 0 END)
          FROM stock_movement_allocations a
          JOIN stock_movements m ON m.id=a.stock_movement_id
          JOIN documents d ON d.id=m.document_id
          WHERE a.batch_id=b.id
        ),0)) AS available_base
      FROM stock_batches b
      WHERE b.product_id=? AND b.stock_location_id IS NOT NULL
      GROUP BY b.stock_location_id
    """,[productId]);
    return {
      for (final row in rows)
        (row['stock_location_id'] as int): (row['available_base'] as num).toDouble(),
    };
  }

  Future<void> _createSchema(Database db, int version) async {
    await db.execute('''CREATE TABLE products (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      code TEXT UNIQUE,
      name TEXT NOT NULL,
      category TEXT,
      base_unit_name TEXT NOT NULL,
      tracking_mode TEXT NOT NULL DEFAULT 'count' CHECK(tracking_mode IN ('count','weight','volume')),
      purchase_price_minor INTEGER NOT NULL DEFAULT 0,
      issue_price_minor INTEGER NOT NULL DEFAULT 0,
      min_stock_base REAL NOT NULL DEFAULT 0,
      is_active INTEGER NOT NULL DEFAULT 1,
      approval_status TEXT NOT NULL DEFAULT 'approved' CHECK(approval_status IN ('pending','approved','rejected')),
      approved_by INTEGER,
      approved_at TEXT,
      rejection_reason TEXT,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL
    )''');
    await db.execute('''CREATE TABLE product_units (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      product_id INTEGER NOT NULL REFERENCES products(id),
      unit_name TEXT NOT NULL,
      factor_to_base REAL NOT NULL CHECK(factor_to_base > 0),
      sort_order INTEGER NOT NULL DEFAULT 0,
      sale_price_minor INTEGER NOT NULL DEFAULT 0 CHECK(sale_price_minor >= 0),
      is_purchase_unit INTEGER NOT NULL DEFAULT 0 CHECK(is_purchase_unit IN (0,1)),
      is_active INTEGER NOT NULL DEFAULT 1,
      created_at TEXT NOT NULL,
      UNIQUE(product_id, unit_name)
    )''');
    await db.execute('''CREATE TABLE suppliers (
      id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, phone TEXT,
      address TEXT, notes TEXT, is_active INTEGER NOT NULL DEFAULT 1,
      created_at TEXT NOT NULL
    )''');
    await db.execute('''CREATE TABLE customers (
      id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, phone TEXT,
      address TEXT, notes TEXT, is_active INTEGER NOT NULL DEFAULT 1,
      created_at TEXT NOT NULL
    )''');
    await db.execute('''CREATE TABLE documents (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      document_no TEXT NOT NULL UNIQUE,
      kind TEXT NOT NULL CHECK(kind IN ('receipt','issue','transfer','return_in','return_out','adjustment')),
      document_type TEXT NOT NULL DEFAULT 'standard',
      status TEXT NOT NULL DEFAULT 'draft' CHECK(status IN ('draft','pending_approval','approved','rejected','cancelled')),
      party_type TEXT CHECK(party_type IN ('supplier','customer','department','warehouse')),
      party_id INTEGER, party_name_snapshot TEXT, notes TEXT, reference_document_id INTEGER REFERENCES documents(id) ON DELETE RESTRICT,
      created_by INTEGER, created_at TEXT NOT NULL, submitted_at TEXT,
      approved_by INTEGER, approved_at TEXT, rejection_reason TEXT,
      delivery_status TEXT NOT NULL DEFAULT 'not_ready' CHECK(delivery_status IN ('not_ready','awaiting_delivery','delivered','partially_delivered')),
      delivered_by INTEGER, delivered_at TEXT, recipient_name TEXT, recipient_signature_note TEXT
    )''');
    await db.execute('''CREATE TABLE document_lines (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      document_id INTEGER NOT NULL REFERENCES documents(id) ON DELETE RESTRICT,
      product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
      product_name_snapshot TEXT NOT NULL, unit_name_snapshot TEXT NOT NULL,
      entered_quantity REAL NOT NULL CHECK(entered_quantity > 0),
      factor_to_base_snapshot REAL NOT NULL CHECK(factor_to_base_snapshot > 0),
      base_quantity REAL NOT NULL CHECK(base_quantity > 0),
      unit_price_minor INTEGER NOT NULL DEFAULT 0,
      packaging_note TEXT, created_at TEXT NOT NULL,
      reference_document_line_id INTEGER REFERENCES document_lines(id) ON DELETE RESTRICT
    )''');
    await db.execute('''CREATE TABLE stock_movements (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      document_id INTEGER NOT NULL REFERENCES documents(id) ON DELETE RESTRICT,
      document_line_id INTEGER NOT NULL REFERENCES document_lines(id) ON DELETE RESTRICT,
      product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
      direction TEXT NOT NULL CHECK(direction IN ('IN','OUT')),
      quantity_base REAL NOT NULL CHECK(quantity_base > 0),
      created_by INTEGER, created_at TEXT NOT NULL,
      UNIQUE(document_line_id)
    )''');
    await db.execute('''CREATE TABLE approval_history (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      document_id INTEGER NOT NULL REFERENCES documents(id) ON DELETE RESTRICT,
      action TEXT NOT NULL CHECK(action IN ('submitted','approved','rejected','cancelled')),
      actor_id INTEGER, actor_name_snapshot TEXT, notes TEXT, created_at TEXT NOT NULL
    )''');
    await db.execute('''CREATE TABLE audit_log (
      id INTEGER PRIMARY KEY AUTOINCREMENT, entity_type TEXT NOT NULL,
      entity_id INTEGER NOT NULL, action TEXT NOT NULL, actor_id INTEGER,
      details TEXT, created_at TEXT NOT NULL
    )''');
    await db.execute('''CREATE TABLE IF NOT EXISTS sync_request_idempotency (
      device_id TEXT NOT NULL,
      idempotency_key TEXT NOT NULL,
      actor_user_id INTEGER NOT NULL,
      request_fingerprint TEXT NOT NULL DEFAULT '',
      response_json TEXT NOT NULL,
      created_at TEXT NOT NULL,
      PRIMARY KEY(device_id,idempotency_key)
    )''');
    await db.execute('''CREATE TABLE customer_payments (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      customer_id INTEGER NOT NULL REFERENCES customers(id) ON DELETE RESTRICT,
      amount_minor INTEGER NOT NULL CHECK(amount_minor > 0),
      payment_date TEXT NOT NULL,
      payment_method TEXT NOT NULL DEFAULT 'cash',
      reference_no TEXT, notes TEXT,
      due_month TEXT,
      created_by INTEGER, created_at TEXT NOT NULL
    )''');
    await db.execute('CREATE INDEX idx_customer_payments_customer_date ON customer_payments(customer_id, payment_date)');
    await db.execute('''CREATE TABLE supplier_payments (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      supplier_id INTEGER NOT NULL REFERENCES suppliers(id) ON DELETE RESTRICT,
      amount_minor INTEGER NOT NULL CHECK(amount_minor > 0),
      payment_date TEXT NOT NULL,
      payment_method TEXT NOT NULL DEFAULT 'cash',
      reference_no TEXT, notes TEXT,
      created_by INTEGER, created_at TEXT NOT NULL
    )''');
    await db.execute('CREATE INDEX idx_supplier_payments_supplier_date ON supplier_payments(supplier_id, payment_date)');
    await db.execute('CREATE TABLE app_settings (setting_key TEXT PRIMARY KEY, setting_value TEXT NOT NULL)');
    await _createAccessControlSchema(db);
    await db.execute('''CREATE TABLE IF NOT EXISTS product_aliases (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE,
      alias TEXT NOT NULL COLLATE NOCASE,
      created_at TEXT NOT NULL,
      UNIQUE(product_id, alias)
    )''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_product_aliases_alias ON product_aliases(alias COLLATE NOCASE)');
    await db.execute('CREATE INDEX idx_product_units_product ON product_units(product_id)');
    await db.execute('CREATE UNIQUE INDEX idx_product_single_purchase_unit ON product_units(product_id) WHERE is_purchase_unit=1');
    await db.execute('CREATE INDEX idx_documents_status ON documents(status, kind)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_documents_report_date ON documents(status,kind,approved_at)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_documents_reference_status_kind ON documents(reference_document_id,status,kind)');
    await db.execute('CREATE INDEX idx_document_lines_document ON document_lines(document_id)');
    await db.execute('CREATE INDEX idx_document_lines_reference ON document_lines(reference_document_line_id)');
    await db.execute('CREATE INDEX idx_movements_product ON stock_movements(product_id, created_at)');
    await db.insert('app_settings', {'setting_key': 'language', 'setting_value': 'ar'});
    await db.insert('app_settings', {'setting_key': 'money_storage_scale', 'setting_value': '1000'});
    await _createExpiryTraceabilitySchema(db);
    await _createStockLocationSchema(db);
    await createMarketAnalyticsSchema(db);
    await createLandedCostSchema(db);
    await _createUserSessionSchema(db);
    await createHrSchema(db);
    await createAccountingSchema(db);
    await db.execute("CREATE UNIQUE INDEX IF NOT EXISTS ux_accounting_inventory_writeoff_source ON accounting_journals(source_type,source_id) WHERE source_type='inventory_write_off' AND source_id IS NOT NULL");
    await createStocktakeSchema(db);
    await createDeviceSyncSchema(db);
    await createOpeningStockSchema(db);
    await createSupplyChainSchema(db);
    await createManufacturingSchema(db);
    await createTransactionSyncSchema(db);
    await createProductCatalogSyncSchema(db);
    await createReplicaChangeLogSchema(db);
    await _createPartySyncIdentitySchema(db);
  }

  Future<void> _createPartySyncIdentitySchema(DatabaseExecutor db) async {
    for (final table in ['suppliers', 'customers']) {
      final columns = await db.rawQuery('PRAGMA table_info($table)');
      if (!columns.any((row) => row['name'] == 'sync_uid')) {
        await db.execute('ALTER TABLE $table ADD COLUMN sync_uid TEXT');
      }
      final prefix = table == 'suppliers' ? 'sup-' : 'cus-';
      await db.execute("UPDATE $table SET sync_uid='$prefix' || lower(hex(randomblob(16))) WHERE sync_uid IS NULL OR trim(sync_uid)=''");
      await db.execute('CREATE UNIQUE INDEX IF NOT EXISTS ux_${table}_sync_uid ON $table(sync_uid)');
      await db.execute('''
        CREATE TRIGGER IF NOT EXISTS trg_${table}_sync_uid_insert
        AFTER INSERT ON $table
        WHEN NEW.sync_uid IS NULL OR trim(NEW.sync_uid)=''
        BEGIN
          UPDATE $table SET sync_uid='$prefix' || lower(hex(randomblob(16))) WHERE id=NEW.id;
        END
      ''');
    }
  }

  Future<void> _createUserSessionSchema(DatabaseExecutor db) async {
    await db.execute('''CREATE TABLE IF NOT EXISTS user_sessions (
      id INTEGER PRIMARY KEY CHECK(id=1),
      user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
      password_hash_snapshot TEXT NOT NULL,
      created_at TEXT NOT NULL,
      last_seen_at TEXT NOT NULL
    )''');
  }

  Future<void> _createAccessControlSchema(DatabaseExecutor db) async {
    await db.execute('''CREATE TABLE IF NOT EXISTS departments (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      name TEXT NOT NULL COLLATE NOCASE UNIQUE,
      description TEXT,
      is_active INTEGER NOT NULL DEFAULT 1 CHECK(is_active IN (0,1)),
      created_at TEXT NOT NULL
    )''');
    await db.execute('''CREATE TABLE IF NOT EXISTS roles (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      name TEXT NOT NULL COLLATE NOCASE UNIQUE,
      description TEXT,
      is_active INTEGER NOT NULL DEFAULT 1 CHECK(is_active IN (0,1)),
      created_at TEXT NOT NULL
    )''');
    await db.execute('''CREATE TABLE IF NOT EXISTS permissions (
      permission_key TEXT PRIMARY KEY,
      label_ar TEXT NOT NULL,
      module TEXT NOT NULL
    )''');
    await db.execute('''CREATE TABLE IF NOT EXISTS users (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      username TEXT NOT NULL COLLATE NOCASE UNIQUE,
      full_name TEXT NOT NULL,
      password_hash TEXT NOT NULL,
      password_salt TEXT NOT NULL DEFAULT '',
      department_id INTEGER REFERENCES departments(id) ON DELETE SET NULL,
      role_id INTEGER REFERENCES roles(id) ON DELETE SET NULL,
      is_primary_admin INTEGER NOT NULL DEFAULT 0 CHECK(is_primary_admin IN (0,1)),
      is_active INTEGER NOT NULL DEFAULT 1 CHECK(is_active IN (0,1)),
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL
    )''');
    await db.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS idx_users_single_primary_admin ON users(is_primary_admin) WHERE is_primary_admin=1'
    );
    await db.execute('''CREATE TABLE IF NOT EXISTS role_permissions (
      role_id INTEGER NOT NULL REFERENCES roles(id) ON DELETE CASCADE,
      permission_key TEXT NOT NULL REFERENCES permissions(permission_key) ON DELETE CASCADE,
      is_allowed INTEGER NOT NULL CHECK(is_allowed IN (0,1)),
      updated_at TEXT NOT NULL,
      PRIMARY KEY(role_id, permission_key)
    )''');
    await db.execute('''CREATE TABLE IF NOT EXISTS user_permissions (
      user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
      permission_key TEXT NOT NULL REFERENCES permissions(permission_key) ON DELETE CASCADE,
      is_allowed INTEGER NOT NULL CHECK(is_allowed IN (0,1)),
      granted_by INTEGER,
      updated_at TEXT NOT NULL,
      PRIMARY KEY(user_id, permission_key)
    )''');
    const permissions = <Map<String,String>>[
      {'permission_key':'receipt.create','label_ar':'إنشاء التوريد','module':'التوريد'},
      {'permission_key':'issue.create','label_ar':'إنشاء الصرف','module':'الصرف'},
      {'permission_key':'documents.view','label_ar':'عرض المستندات وحركاتها','module':'المستندات'},
      {'permission_key':'document.approve','label_ar':'اعتماد المستندات','module':'الاعتمادات'},
      {'permission_key':'returns.manage','label_ar':'إدارة المرتجعات','module':'المرتجعات'},
      {'permission_key':'supplier.view','label_ar':'عرض الموردين وكشوفهم','module':'الموردون'},
      {'permission_key':'supplier.payment','label_ar':'تسجيل دفعات الموردين','module':'الموردون'},
      {'permission_key':'customer.view','label_ar':'عرض العملاء وكشوفهم','module':'العملاء'},
      {'permission_key':'customer.payment','label_ar':'تسجيل دفعات العملاء','module':'العملاء'},
      {'permission_key':'stock.count','label_ar':'الجرد','module':'المخزون'},
      {'permission_key':'stock.opening','label_ar':'إدخال واعتماد مخزون أول المدة','module':'المخزون'},
      {'permission_key':'products.manage','label_ar':'إدارة المنتجات','module':'المنتجات'},
      {'permission_key':'reports.view','label_ar':'عرض التقارير','module':'التقارير'},
      {'permission_key':'users.manage','label_ar':'إدارة المستخدمين','module':'الإدارة'},
      {'permission_key':'departments.manage','label_ar':'إدارة الأقسام','module':'الإدارة'},
      {'permission_key':'roles.manage','label_ar':'إدارة الأدوار والصلاحيات','module':'الإدارة'},
      {'permission_key':'settings.manage','label_ar':'إعدادات المؤسسة','module':'الإعدادات'},
      {'permission_key':'competitor_confidential_view','label_ar':'الاطلاع على معلومات المنافسين السرية','module':'معلومات سرية'},
    ];
    for (final permission in permissions) {
      await db.insert('permissions', permission,
        conflictAlgorithm: ConflictAlgorithm.ignore);
    }
    await db.insert('app_settings', {
      'setting_key':'company_name','setting_value':''
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    await createHrSchema(db);
  }

  Future<void> _createExpiryTraceabilitySchema(DatabaseExecutor db) async {
    await db.execute('''CREATE TABLE IF NOT EXISTS document_line_expiry_splits (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      document_line_id INTEGER NOT NULL REFERENCES document_lines(id) ON DELETE RESTRICT,
      expiry_date TEXT,
      entered_quantity REAL NOT NULL CHECK(entered_quantity > 0),
      unit_name_snapshot TEXT NOT NULL,
      factor_to_base_snapshot REAL NOT NULL CHECK(factor_to_base_snapshot > 0),
      quantity_base REAL NOT NULL CHECK(quantity_base > 0),
      created_at TEXT NOT NULL
    )''');
    await db.execute('''CREATE TABLE IF NOT EXISTS stock_batches (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
      receipt_document_id INTEGER NOT NULL REFERENCES documents(id) ON DELETE RESTRICT,
      receipt_document_line_id INTEGER NOT NULL REFERENCES document_lines(id) ON DELETE RESTRICT,
      expiry_date TEXT,
      received_quantity_base REAL NOT NULL CHECK(received_quantity_base > 0),
      received_quantity REAL NOT NULL CHECK(received_quantity > 0),
      unit_name_snapshot TEXT NOT NULL,
      factor_to_base_snapshot REAL NOT NULL CHECK(factor_to_base_snapshot > 0),
      created_at TEXT NOT NULL
    )''');
    await db.execute('''CREATE TABLE IF NOT EXISTS stock_movement_allocations (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      stock_movement_id INTEGER NOT NULL REFERENCES stock_movements(id) ON DELETE RESTRICT,
      batch_id INTEGER NOT NULL REFERENCES stock_batches(id) ON DELETE RESTRICT,
      quantity_base REAL NOT NULL CHECK(quantity_base > 0),
      entered_quantity REAL NOT NULL CHECK(entered_quantity > 0),
      unit_name_snapshot TEXT NOT NULL,
      factor_to_base_snapshot REAL NOT NULL CHECK(factor_to_base_snapshot > 0)
    )''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_expiry_splits_line ON document_line_expiry_splits(document_line_id)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_stock_batches_product_expiry ON stock_batches(product_id,expiry_date)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_movement_allocations_batch ON stock_movement_allocations(batch_id)');
  }

  /// Persists a complete document aggregate in the outbox using the same
  /// SQLite transaction as the business change.
  Future<void> _enqueueDocumentSnapshot({
    required DatabaseExecutor transaction,
    required int documentId,
    required String originDeviceId,
    required String transactionType,
    required int actorUserId,
  }) async {
    final payload = await const DocumentTransactionSnapshotBuilder().build(
      transaction: transaction,
      documentId: documentId,
      originDeviceId: originDeviceId,
    );
    final actors = await transaction.query(
      'users',
      columns: ['username'],
      where: 'id=?',
      whereArgs: [actorUserId],
      limit: 1,
    );
    final actorUsername = actors.isEmpty
        ? null
        : actors.single['username']?.toString();
    await const SyncTransactionOutbox().enqueue(
      transaction: transaction,
      originDeviceId: originDeviceId,
      transactionType: transactionType,
      schemaVersion: 1,
      actorId: actorUsername,
      payload: payload,
    );
  }

  /// Public transaction-scoped bridge for feature extensions that post a
  /// document aggregate outside this library file.
  Future<void> enqueueDocumentSnapshotForSync({
    required DatabaseExecutor transaction,
    required int documentId,
    required String originDeviceId,
    required String transactionType,
    required int actorUserId,
  }) => _enqueueDocumentSnapshot(
    transaction: transaction,
    documentId: documentId,
    originDeviceId: originDeviceId,
    transactionType: transactionType,
    actorUserId: actorUserId,
  );
  /// Captures a customer/supplier payment as a portable business operation.
  /// The outbox insert shares the payment's SQLite transaction, so a committed
  /// payment cannot be lost from the synchronization queue after a crash.
  Future<void> _enqueuePartyPaymentSnapshot({
    required DatabaseExecutor transaction,
    required int paymentId,
    required String partyTable,
    required int partyId,
    required String originDeviceId,
    required int actorUserId,
    required String transactionType,
  }) async {
    final partyRows = await transaction.query(
      partyTable,
      columns: ['sync_uid'],
      where: 'id=?',
      whereArgs: [partyId],
      limit: 1,
    );
    final partyUid = partyRows.isEmpty
        ? null
        : partyRows.single['sync_uid']?.toString();
    if (partyUid == null || partyUid.isEmpty) {
      throw StateError('Payment party has no stable synchronization identity');
    }

    final paymentTable = partyTable == 'customers'
        ? 'customer_payments'
        : 'supplier_payments';
    final paymentRows = await transaction.query(
      paymentTable,
      where: 'id=?',
      whereArgs: [paymentId],
      limit: 1,
    );
    if (paymentRows.isEmpty) throw StateError('Payment not found after insert');
    final payment = paymentRows.single;
    final actorRows = await transaction.query(
      'users',
      columns: ['username'],
      where: 'id=?',
      whereArgs: [actorUserId],
      limit: 1,
    );
    final actorUsername = actorRows.isEmpty
        ? null
        : actorRows.single['username']?.toString();
    final paymentUid = await const SyncEntityIdentityStore().ensureLocalIdentity(
      transaction: transaction,
      entityType: transactionType.replaceAll('.', '_'),
      originDeviceId: originDeviceId,
      localId: paymentId.toString(),
    );

    await const SyncTransactionOutbox().enqueue(
      transaction: transaction,
      originDeviceId: originDeviceId,
      transactionType: transactionType,
      schemaVersion: 1,
      actorId: actorUsername,
      payload: <String, Object?>{
        'payment_uid': paymentUid,
        'party_type': partyTable == 'customers' ? 'customer' : 'supplier',
        'party_sync_uid': partyUid,
        'amount_minor': payment['amount_minor'],
        'payment_date': payment['payment_date'],
        'due_month': payment['due_month'],
        'payment_method': payment['payment_method'],
        'reference_no': payment['reference_no'],
        'notes': payment['notes'],
        'created_by_username': actorUsername,
        'created_at': payment['created_at'],
      },
    );
  }

  Future<double> getAvailableStock(int productId) async {
    final db = await database;
    final rows = await db.rawQuery('''SELECT
      COALESCE((SELECT SUM(CASE WHEN direction='IN' THEN quantity_base ELSE -quantity_base END)
        FROM stock_movements WHERE product_id=?),0)
      - COALESCE((SELECT SUM(CASE WHEN action='flag' THEN quantity_base
        WHEN action IN ('write_off','restore') THEN -quantity_base ELSE 0 END)
        FROM hr_inventory_condition_events WHERE product_id=? AND condition_type='damaged'),0) AS balance
    ''', [productId,productId]);
    return (rows.first['balance'] as num?)?.toDouble() ?? 0;
  }


  Future<double> _batchAvailableBase(DatabaseExecutor txn, int batchId) async {
    final rows = await txn.rawQuery("""
      SELECT b.received_quantity_base-COALESCE((
        SELECT SUM(CASE WHEN m.direction='OUT' THEN a.quantity_base WHEN m.direction='IN' AND d.kind IN ('return_in','adjustment') THEN -a.quantity_base ELSE 0 END)
        FROM stock_movement_allocations a
        JOIN stock_movements m ON m.id=a.stock_movement_id
        JOIN documents d ON d.id=m.document_id
        WHERE a.batch_id=b.id
      ),0) AS available_base
      FROM stock_batches b WHERE b.id=?
    """,[batchId]);
    if(rows.isEmpty) throw StateError('Original stock batch not found');
    return (rows.first['available_base'] as num).toDouble();
  }

  Future<double> _activeReturnedBase(DatabaseExecutor txn, int sourceLineId, {int? excludingDocumentId}) async {
    final rows=await txn.rawQuery("""
      SELECT COALESCE(SUM(l.base_quantity),0) AS returned_base
      FROM document_lines l JOIN documents d ON d.id=l.document_id
      WHERE l.reference_document_line_id=?
        AND d.kind IN ('return_in','return_out')
        AND d.status IN ('pending_approval','approved')
        AND (? IS NULL OR d.id<>?)
    """,[sourceLineId,excludingDocumentId,excludingDocumentId]);
    return (rows.first['returned_base'] as num).toDouble();
  }

  Future<void> _validateReturnDocument(DatabaseExecutor txn, Map<String,Object?> doc, {int? excludingDocumentId}) async {
    final kind=doc['kind'] as String;
    if(kind!='return_in' && kind!='return_out') return;
    final sourceKind=kind=='return_in'?'issue':'receipt';
    final sourceId=doc['reference_document_id'] as int?;
    if(sourceId==null) throw StateError('Return must reference its original invoice');
    final sourceDocs=await txn.query('documents',where:'id=? AND kind=? AND status=?',
      whereArgs:[sourceId,sourceKind,'approved'],limit:1);
    if(sourceDocs.isEmpty) throw StateError('Original invoice is not approved or does not match this return');
    final lines=await txn.query('document_lines',where:'document_id=?',whereArgs:[doc['id']]);
    for(final line in lines){
      final sourceLineId=line['reference_document_line_id'] as int?;
      if(sourceLineId==null) throw StateError('Every return line must reference an original invoice line');
      final sourceLines=await txn.query('document_lines',where:'id=? AND document_id=?',
        whereArgs:[sourceLineId,sourceId],limit:1);
      if(sourceLines.isEmpty) throw StateError('Original invoice line not found');
      final source=sourceLines.first;
      if(source['product_id']!=line['product_id']) throw StateError('Return product does not match the original invoice line');
      final returned=await _activeReturnedBase(txn,sourceLineId,excludingDocumentId:excludingDocumentId);
      final thisBase=(line['base_quantity'] as num).toDouble();
      final originalBase=(source['base_quantity'] as num).toDouble();
      if(returned+thisBase>originalBase+0.000001) {
        throw StateError('Return quantity exceeds the unreturned quantity on the original invoice');
      }
      if(kind=='return_out'){
        final movements=await txn.query('stock_movements',where:'document_line_id=? AND direction=?',
          whereArgs:[sourceLineId,'IN'],limit:1);
        if(movements.isEmpty) throw StateError('Original supplier receipt has no posted stock batch');
        final allocations=await txn.query('stock_movement_allocations',
          where:'stock_movement_id=?',whereArgs:[movements.first['id']]);
        var available=0.0;
        for(final allocation in allocations){
          final batchId=allocation['batch_id'] as int;
          final batchAvailable=await _batchAvailableBase(txn,batchId);
          available+=batchAvailable<0?0:batchAvailable;
        }
        final otherPending=await txn.rawQuery("""
          SELECT COALESCE(SUM(l.base_quantity),0) AS qty
          FROM document_lines l JOIN documents d ON d.id=l.document_id
          WHERE l.reference_document_line_id=? AND d.kind='return_out'
            AND d.status='pending_approval' AND d.id<>?
        """,[sourceLineId,excludingDocumentId??-1]);
        final reserved=(otherPending.first['qty'] as num).toDouble();
        if(reserved+thisBase>available+0.000001){
          throw StateError('Returned supplier goods exceed the available quantity from the original receipt batch');
        }
      }
    }
  }

  Future<int> createReturnDocument({
    required int originalDocumentId,
    required String kind,
    required int createdBy,
    required List<Map<String,Object?>> lines,
    String? notes,
  }) async {
    if(kind!='return_in' && kind!='return_out') throw ArgumentError('Unsupported return kind');
    if(lines.isEmpty) throw ArgumentError('Return must contain at least one line');
    final originDeviceId = (await DeviceIdentity.loadOrCreate()).deviceId;
    final db=await database;
    return db.transaction((txn) async {
      final sourceRows=await txn.query('documents',where:'id=? AND status=?',
        whereArgs:[originalDocumentId,'approved'],limit:1);
      if(sourceRows.isEmpty) throw StateError('Original invoice must be approved');
      final source=sourceRows.first;
      final expectedKind=kind=='return_in'?'issue':'receipt';
      final expectedParty=kind=='return_in'?'customer':'supplier';
      if(source['kind']!=expectedKind || source['party_type']!=expectedParty){
        throw StateError('Return type does not match the original invoice');
      }
      final now=DateTime.now().toIso8601String();
      final stamp=DateTime.now().microsecondsSinceEpoch;
      final docId=await txn.insert('documents',{
        'document_no':(kind=='return_in'?'RTI':'RTO')+'-'+stamp.toString(),
        'kind':kind,'status':'draft','party_type':source['party_type'],
        'party_id':source['party_id'],'party_name_snapshot':source['party_name_snapshot'],
        'notes':notes,'created_by':createdBy,'created_at':now,
        'reference_document_id':originalDocumentId,
      });
      final usedLines=<int>{};
      for(final input in lines){
        final sourceLineId=input['source_line_id'] as int;
        if(!usedLines.add(sourceLineId)) throw ArgumentError('Duplicate original invoice line in return');
        final sourceLineRows=await txn.query('document_lines',where:'id=? AND document_id=?',
          whereArgs:[sourceLineId,originalDocumentId],limit:1);
        if(sourceLineRows.isEmpty) throw StateError('Original invoice line not found');
        final sourceLine=sourceLineRows.first;
        final qty=(input['quantity'] as num).toDouble();
        if(!qty.isFinite || qty<=0) throw ArgumentError('Return quantity must be positive');
        final factor=(sourceLine['factor_to_base_snapshot'] as num).toDouble();
        final baseQty=convertToBaseQuantity(enteredQuantity:qty,factorToBase:factor);
        final already=await _activeReturnedBase(txn,sourceLineId);
        if(already+baseQty>(sourceLine['base_quantity'] as num).toDouble()+0.000001){
          throw StateError('Return quantity exceeds the unreturned quantity on the original invoice');
        }
        await txn.insert('document_lines',{
          'document_id':docId,'product_id':sourceLine['product_id'],
          'product_name_snapshot':sourceLine['product_name_snapshot'],
          'unit_name_snapshot':sourceLine['unit_name_snapshot'],
          'entered_quantity':qty,'factor_to_base_snapshot':factor,
          'base_quantity':baseQty,'unit_price_minor':sourceLine['unit_price_minor'],
          'packaging_note':input['reason'],'created_at':now,
          'reference_document_line_id':sourceLineId,
        });
      }
      final docRows=await txn.query('documents',where:'id=?',whereArgs:[docId],limit:1);
      await _validateReturnDocument(txn,docRows.first);
      await _enqueueDocumentSnapshot(
        transaction: txn,
        documentId: docId,
        originDeviceId: originDeviceId,
        transactionType: 'document.draft_created',
        actorUserId: createdBy,
      );
      return docId;
    });
  }

  // Only pending documents can be approved. Posting and status transition are atomic.
  Future<void> approveDocument({required int documentId, required int approverId}) async {
    final originDeviceId = (await DeviceIdentity.loadOrCreate()).deviceId;
    final db = await database;
    await db.transaction((txn) async {
      final docs = await txn.query('documents', where: 'id = ?', whereArgs: [documentId], limit: 1);
      if (docs.isEmpty) throw StateError('Document not found');
      final doc = docs.first;
      if (doc['status'] != 'pending_approval') throw StateError('Only pending documents can be approved');
      final kind = doc['kind'] as String;
      if (!['receipt','issue','return_in','return_out'].contains(kind)) throw StateError('Unsupported document kind');
      final lines = await txn.query('document_lines', where: 'document_id = ?', whereArgs: [documentId]);
      if (lines.isEmpty) throw StateError('Cannot approve an empty document');
      if (kind == 'issue') {
        // Aggregate repeated product lines (e.g. carton + pack + piece)
        // before validating; checking each line independently can overspend.
        final requestedByProduct = <int, double>{};
        final nameByProduct = <int, String>{};
        for (final line in lines) {
          final productId = line['product_id'] as int;
          requestedByProduct.update(
            productId,
            (current) => current + (line['base_quantity'] as num).toDouble(),
            ifAbsent: () => (line['base_quantity'] as num).toDouble(),
          );
          nameByProduct[productId] = line['product_name_snapshot'] as String;
        }
        for (final entry in requestedByProduct.entries) {
          final rows = await txn.rawQuery('''SELECT
            COALESCE((SELECT SUM(CASE WHEN direction='IN' THEN quantity_base ELSE -quantity_base END)
              FROM stock_movements WHERE product_id=?),0)
            - COALESCE((SELECT SUM(CASE WHEN action='flag' THEN quantity_base
              WHEN action IN ('write_off','restore') THEN -quantity_base ELSE 0 END)
              FROM hr_inventory_condition_events WHERE product_id=? AND condition_type='damaged'),0) AS balance
          ''', [entry.key,entry.key]);
          final balance = (rows.first['balance'] as num).toDouble();
          if (entry.value > balance) {
            throw StateError('Insufficient stock for ${nameByProduct[entry.key]}');
          }
        }
      }
      if(kind=='return_in' || kind=='return_out') await _validateReturnDocument(txn,doc,excludingDocumentId:documentId);
      final now = DateTime.now().toIso8601String();
      for(final line in lines){
        final movementId=await txn.insert('stock_movements',{
          'document_id':documentId,'document_line_id':line['id'],
          'product_id':line['product_id'],'direction':(kind=='receipt'||kind=='return_in')?'IN':'OUT',
          'quantity_base':line['base_quantity'],
          'stock_location_id':kind=='receipt'?doc['stock_location_id']:null,
          'created_by':approverId,'created_at':now,
        });
        if(kind=='receipt'){
          final splits=await txn.query('document_line_expiry_splits',
            where:'document_line_id=?',whereArgs:[line['id']],orderBy:'id');
          if(splits.isEmpty){
            final batchId=await txn.insert('stock_batches',{
              'product_id':line['product_id'],'receipt_document_id':documentId,
              'receipt_document_line_id':line['id'],'stock_location_id':doc['stock_location_id'],'expiry_date':null,
              'received_quantity_base':line['base_quantity'],'received_quantity':line['entered_quantity'],
              'unit_name_snapshot':line['unit_name_snapshot'],
              'factor_to_base_snapshot':line['factor_to_base_snapshot'],'created_at':now,
            });
            await txn.insert('stock_movement_allocations',{
              'stock_movement_id':movementId,'batch_id':batchId,
              'quantity_base':line['base_quantity'],'entered_quantity':line['entered_quantity'],
              'unit_name_snapshot':line['unit_name_snapshot'],
              'factor_to_base_snapshot':line['factor_to_base_snapshot'],
            });
          }else{
            for(final split in splits){
              final batchId=await txn.insert('stock_batches',{
                'product_id':line['product_id'],'receipt_document_id':documentId,
                'receipt_document_line_id':line['id'],'stock_location_id':doc['stock_location_id'],'expiry_date':split['expiry_date'],
                'received_quantity_base':split['quantity_base'],'received_quantity':split['entered_quantity'],
                'unit_name_snapshot':split['unit_name_snapshot'],
                'factor_to_base_snapshot':split['factor_to_base_snapshot'],'created_at':now,
              });
              await txn.insert('stock_movement_allocations',{
                'stock_movement_id':movementId,'batch_id':batchId,
                'quantity_base':split['quantity_base'],'entered_quantity':split['entered_quantity'],
                'unit_name_snapshot':split['unit_name_snapshot'],
                'factor_to_base_snapshot':split['factor_to_base_snapshot'],
              });
            }
          }
        }else if(kind=='return_out'){
          final sourceLineId=line['reference_document_line_id'] as int;
          final sourceMovementRows=await txn.query('stock_movements',
            where:'document_line_id=? AND direction=?',whereArgs:[sourceLineId,'IN'],limit:1);
          if(sourceMovementRows.isEmpty) throw StateError('Original receipt stock movement not found');
          final sourceAllocations=await txn.query('stock_movement_allocations',
            where:'stock_movement_id=?',whereArgs:[sourceMovementRows.first['id']],orderBy:'id');
          var remaining=(line['base_quantity'] as num).toDouble();
          final allocationsToReturn = doc['document_type']=='production_return'
            ? sourceAllocations.reversed : sourceAllocations;
          for(final sourceAllocation in allocationsToReturn){
            if(remaining<=0.000001) break;
            final batchId=sourceAllocation['batch_id'] as int;
            final available=await _batchAvailableBase(txn,batchId);
            if(available<=0.000001) continue;
            final take=available<remaining?available:remaining;
            final factor=(line['factor_to_base_snapshot'] as num).toDouble();
            await txn.insert('stock_movement_allocations',{
              'stock_movement_id':movementId,'batch_id':batchId,
              'quantity_base':take,'entered_quantity':take/factor,
              'unit_name_snapshot':line['unit_name_snapshot'],
              'factor_to_base_snapshot':factor,
            });
            remaining-=take;
          }
          if(remaining>0.000001) throw StateError('Insufficient available quantity in the original supplier batch');
        }else if(kind=='return_in'){
          final sourceLineId=line['reference_document_line_id'] as int;
          final sourceMovementRows=await txn.query('stock_movements',
            where:'document_line_id=? AND direction=?',whereArgs:[sourceLineId,'OUT'],limit:1);
          if(sourceMovementRows.isEmpty) throw StateError('Original issue stock movement not found');
          final sourceAllocations=await txn.query('stock_movement_allocations',
            where:'stock_movement_id=?',whereArgs:[sourceMovementRows.first['id']],orderBy:'id');
          var remaining=(line['base_quantity'] as num).toDouble();
          for(final sourceAllocation in sourceAllocations){
            if(remaining<=0.000001) break;
            final batchId=sourceAllocation['batch_id'] as int;
            final soldFromBatch=(sourceAllocation['quantity_base'] as num).toDouble();
            final priorReturns=await txn.rawQuery("""
              SELECT COALESCE(SUM(a.quantity_base),0) AS returned_base
              FROM stock_movement_allocations a
              JOIN stock_movements m ON m.id=a.stock_movement_id
              JOIN documents d ON d.id=m.document_id
              JOIN document_lines rl ON rl.id=m.document_line_id
              WHERE a.batch_id=? AND m.direction='IN' AND d.kind='return_in'
                AND rl.reference_document_line_id=?
            """,[batchId,sourceLineId]);
            final already=(priorReturns.first['returned_base'] as num).toDouble();
            final capacity=soldFromBatch-already;
            if(capacity<=0.000001) continue;
            final take=capacity<remaining?capacity:remaining;
            final factor=(line['factor_to_base_snapshot'] as num).toDouble();
            await txn.insert('stock_movement_allocations',{
              'stock_movement_id':movementId,'batch_id':batchId,
              'quantity_base':take,'entered_quantity':take/factor,
              'unit_name_snapshot':line['unit_name_snapshot'],
              'factor_to_base_snapshot':factor,
            });
            remaining-=take;
          }
          if(remaining>0.000001) throw StateError('Returned quantity cannot be matched to the original sold batches');
        }else{
          var remaining=(line['base_quantity'] as num).toDouble();
          final today=DateTime.now().toIso8601String().substring(0,10);
          final batches=await txn.rawQuery("""
            SELECT b.*,b.received_quantity_base-COALESCE((
              SELECT SUM(CASE WHEN sm.direction='OUT' THEN a.quantity_base WHEN sm.direction='IN' AND sd.kind='return_in' THEN -a.quantity_base ELSE 0 END) FROM stock_movement_allocations a
              JOIN stock_movements sm ON sm.id=a.stock_movement_id
              JOIN documents sd ON sd.id=sm.document_id
              WHERE a.batch_id=b.id
            ),0) available_base
            FROM stock_batches b
            WHERE b.product_id=? AND (b.expiry_date IS NULL OR b.expiry_date>=?)
            ORDER BY CASE WHEN b.expiry_date IS NULL THEN 1 ELSE 0 END,
              b.expiry_date ASC,b.created_at ASC,b.id ASC
          """,[line['product_id'],today]);
          for(final batch in batches){
            if(remaining<=0.000001) break;
            final available=(batch['available_base'] as num).toDouble();
            if(available<=0.000001) continue;
            final take=available<remaining?available:remaining;
            final factor=(line['factor_to_base_snapshot'] as num).toDouble();
            await txn.insert('stock_movement_allocations',{
              'stock_movement_id':movementId,'batch_id':batch['id'],
              'quantity_base':take,'entered_quantity':take/factor,
              'unit_name_snapshot':line['unit_name_snapshot'],
              'factor_to_base_snapshot':factor,
            });
            remaining-=take;
          }
          if(remaining>0.000001) throw StateError('Insufficient non-expired stock for ${line['product_name_snapshot']}');
        }
      }
      await txn.update('documents', {
        'status': 'approved', 'approved_by': approverId, 'approved_at': now,
        'delivery_status': kind == 'issue' && doc['document_type'] != 'sale' ? 'awaiting_delivery' : 'not_ready',
      }, where: 'id = ?', whereArgs: [documentId]);
      await txn.insert('approval_history', {
        'document_id': documentId, 'action': 'approved', 'actor_id': approverId,
        'actor_name_snapshot': 'User #$approverId', 'created_at': now,
      });
      if (doc['document_type']=='production_issue') {
        await txn.update('manufacturing_orders', {'status':'materials_issued'},
          where:'issue_document_id=?', whereArgs:[documentId]);
      } else if (doc['document_type']=='manufacturing_output') {
        await txn.update('manufacturing_orders', {
          'status':'completed','completed_at':now,
        }, where:'output_document_id=?', whereArgs:[documentId]);
      }
      await _enqueueDocumentSnapshot(
        transaction: txn,
        documentId: documentId,
        originDeviceId: originDeviceId,
        transactionType: 'document.approved',
        actorUserId: approverId,
      );
    });
  }

  Future<void> confirmDelivery({required int documentId, required int userId, required String recipientName, String? signatureNote}) async {
    final originDeviceId = (await DeviceIdentity.loadOrCreate()).deviceId;
    final db = await database;
    await db.transaction((txn) async {
      final rows = await txn.query('documents', where: 'id = ?', whereArgs: [documentId], limit: 1);
      if (rows.isEmpty) throw StateError('Document not found');
      final doc = rows.first;
      if (doc['kind'] != 'issue' || doc['document_type'] == 'sale' || doc['status'] != 'approved') throw StateError('Only approved issue documents can be delivered');
      if (doc['delivery_status'] == 'delivered') throw StateError('Already delivered');
      await txn.update('documents', {
        'delivery_status': 'delivered', 'delivered_by': userId,
        'delivered_at': DateTime.now().toIso8601String(),
        'recipient_name': recipientName, 'recipient_signature_note': signatureNote,
      }, where: 'id = ?', whereArgs: [documentId]);
      await _enqueueDocumentSnapshot(
        transaction: txn,
        documentId: documentId,
        originDeviceId: originDeviceId,
        transactionType: 'document.delivered',
        actorUserId: userId,
      );
    });
  }
}


extension WmsCatalogOperations on WmsDatabase {
  Future<List<Map<String, Object?>>> listProducts() async {
    final db = await database;
    return db.rawQuery('''
      SELECT p.*,
        COALESCE((SELECT GROUP_CONCAT(pa.alias, ' | ') FROM product_aliases pa WHERE pa.product_id=p.id), '') AS search_aliases,
        (COALESCE((SELECT SUM(CASE WHEN m.direction='IN' THEN m.quantity_base ELSE -m.quantity_base END)
          FROM stock_movements m WHERE m.product_id=p.id),0)
          - COALESCE((SELECT SUM(CASE WHEN c.action='flag' THEN c.quantity_base
            WHEN c.action IN ('write_off','restore') THEN -c.quantity_base ELSE 0 END)
            FROM hr_inventory_condition_events c WHERE c.product_id=p.id AND c.condition_type='damaged'),0)) AS stock_base,
        (SELECT MIN(b.expiry_date) FROM stock_batches b
          WHERE b.product_id=p.id AND b.expiry_date IS NOT NULL
          AND b.received_quantity_base-COALESCE((
            SELECT SUM(CASE WHEN om.direction='OUT' THEN a.quantity_base WHEN om.direction='IN' AND od.kind='return_in' THEN -a.quantity_base ELSE 0 END) FROM stock_movement_allocations a
            JOIN stock_movements om ON om.id=a.stock_movement_id
            JOIN documents od ON od.id=om.document_id
            WHERE a.batch_id=b.id
          ),0)>0) AS nearest_expiry_date,
        COALESCE(
          (SELECT MAX(m.created_at) FROM stock_movements m WHERE m.product_id=p.id AND m.direction='OUT'),
          (SELECT MAX(m.created_at) FROM stock_movements m WHERE m.product_id=p.id AND m.direction='IN')
        ) AS last_activity_at
      FROM products p WHERE p.is_active=1 AND p.approval_status='approved' ORDER BY p.name COLLATE NOCASE
    ''');
  }

  Future<List<Map<String, Object?>>> listPendingProducts() async {
    final db = await database;
    return db.rawQuery("""
      SELECT p.*,
        COALESCE((SELECT GROUP_CONCAT(pa.alias, ' | ') FROM product_aliases pa WHERE pa.product_id=p.id), '') AS search_aliases
      FROM products p
      WHERE p.approval_status IN ('pending','rejected') AND p.is_active=0
      ORDER BY p.created_at,p.id
    """);
  }

  Future<void> approveProduct({required int productId, required int approverId}) async {
    final db = await database;
    await db.transaction((txn) async {
      final rows = await txn.query('products',
        where:"id=? AND approval_status='pending'", whereArgs:[productId], limit:1);
      if (rows.isEmpty) throw StateError('Pending product not found');
      final now = DateTime.now().toIso8601String();
      await txn.update('products', {
        'approval_status':'approved',
        'is_active':1,
        'approved_by':approverId,
        'approved_at':now,
        'rejection_reason':null,
        'updated_at':now,
      }, where:'id=?', whereArgs:[productId]);
      await txn.insert('audit_log', {
        'entity_type':'product','entity_id':productId,'action':'approved',
        'actor_id':approverId,'details':'Product details reviewed and approved',
        'created_at':now,
      });
    });
  }

  Future<void> rejectProduct({required int productId, required int approverId, required String reason}) async {
    final normalizedReason = reason.trim();
    if (normalizedReason.isEmpty) throw ArgumentError('A rejection reason is required');
    final db = await database;
    await db.transaction((txn) async {
      final rows = await txn.query('products',
        where:"id=? AND approval_status='pending'", whereArgs:[productId], limit:1);
      if (rows.isEmpty) throw StateError('Pending product not found');
      final now = DateTime.now().toIso8601String();
      await txn.update('products', {
        'approval_status':'rejected',
        'is_active':0,
        'approved_by':approverId,
        'approved_at':now,
        'rejection_reason':normalizedReason,
        'updated_at':now,
      }, where:'id=?', whereArgs:[productId]);
      await txn.insert('audit_log', {
        'entity_type':'product','entity_id':productId,'action':'rejected',
        'actor_id':approverId,'details':normalizedReason,
        'created_at':now,
      });
    });
  }

  Future<List<Map<String, Object?>>> listUnits(int productId) async {
    final db = await database;
    return db.query('product_units', where: 'product_id=? AND is_active=1',
      whereArgs: [productId], orderBy: 'sort_order, id');
  }

  Future<List<Map<String, Object?>>> listPurchaseUnits(int productId) async {
    final db = await database;
    return db.query('product_units',
      where: 'product_id=? AND is_active=1 AND is_purchase_unit=1',
      whereArgs: [productId], orderBy: 'sort_order, id');
  }

  /// Products previously received from this supplier, ranked by repeat use
  /// and recency. Pending approvals are included so the next receipt can be
  /// prepared without waiting for the approval workflow to finish.
  Future<List<Map<String, Object?>>> listSupplierProductSuggestions(int supplierId) async {
    final db = await database;
    return db.rawQuery("""
      SELECT p.*,
        COUNT(DISTINCT d.id) AS supplier_receipt_count,
        MAX(d.created_at) AS last_supplied_at,
        (
          SELECT l2.unit_price_minor
          FROM document_lines l2
          JOIN documents d2 ON d2.id=l2.document_id
          WHERE l2.product_id=p.id
            AND d2.kind='receipt'
            AND d2.party_type='supplier'
            AND d2.party_id=?
            AND d2.status IN ('pending_approval','approved')
          ORDER BY d2.created_at DESC,d2.id DESC,l2.id DESC
          LIMIT 1
        ) AS last_unit_price_minor,
        (
          SELECT l2.unit_name_snapshot
          FROM document_lines l2
          JOIN documents d2 ON d2.id=l2.document_id
          WHERE l2.product_id=p.id
            AND d2.kind='receipt'
            AND d2.party_type='supplier'
            AND d2.party_id=?
            AND d2.status IN ('pending_approval','approved')
          ORDER BY d2.created_at DESC,d2.id DESC,l2.id DESC
          LIMIT 1
        ) AS last_unit_name_snapshot
      FROM products p
      JOIN document_lines l ON l.product_id=p.id
      JOIN documents d ON d.id=l.document_id
      WHERE p.is_active=1
        AND d.kind='receipt'
        AND d.party_type='supplier'
        AND d.party_id=?
        AND d.status IN ('pending_approval','approved')
      GROUP BY p.id
      ORDER BY supplier_receipt_count DESC,last_supplied_at DESC,p.name COLLATE NOCASE
    """, [supplierId,supplierId,supplierId]);
  }

  Future<int> saveProduct({
    required String name,
    required String baseUnit,
    required String trackingMode,
    required List<Map<String, Object?>> units,
    String? code,
    String? category,
    List<String> aliases = const [],
  }) async {
    if (name.trim().isEmpty || baseUnit.trim().isEmpty) {
      throw ArgumentError('Product name and base unit are required');
    }
    validateUnitDefinitions(units, baseUnit);
    final purchaseUnitCount = units.where((u) => u['is_purchase_unit'] == true).length;
    if (purchaseUnitCount != 1) {
      throw ArgumentError('Exactly one purchase unit must be defined for each product');
    }
    final db = await database;
    return db.transaction((txn) async {
      final now = DateTime.now().toIso8601String();
      final id = await txn.insert('products', {
        'name': name.trim(), 'code': code?.trim().isEmpty == true ? null : code?.trim(),
        'category': category, 'base_unit_name': baseUnit,
        'tracking_mode': trackingMode, 'is_active':0,
        'approval_status':'pending',
        'created_at': now, 'updated_at': now,
      });
      for (var i = 0; i < units.length; i++) {
        final u = units[i];
        final factor = (u['factor_to_base'] as num).toDouble();
        if (factor <= 0) throw ArgumentError('Unit conversion must be positive');
        await txn.insert('product_units', {
          'product_id': id, 'unit_name': u['unit_name'],
          'factor_to_base': factor, 'sort_order': i,
          'sale_price_minor': (u['sale_price_minor'] as num?)?.round() ?? 0,
          'is_purchase_unit': (u['is_purchase_unit'] as bool? ?? false) ? 1 : 0,
          'created_at': now,
        });
      }
      final seenAliases = <String>{name.trim().toLowerCase()};
      for (final rawAlias in aliases) {
        final alias = rawAlias.trim();
        if (alias.isEmpty || !seenAliases.add(alias.toLowerCase())) continue;
        await txn.insert('product_aliases', {
          'product_id': id, 'alias': alias, 'created_at': now,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      return id;
    });
  }

  Future<List<Map<String, Object?>>> listParties(String table) async {
    if (table != 'suppliers' && table != 'customers') {
      throw ArgumentError('Unsupported party table');
    }
    final db = await database;
    return db.query(table, where: 'is_active=1', orderBy: 'name COLLATE NOCASE');
  }

  Future<int> saveParty({required bool supplier, required String name, String? phone, String? address, String? notes}) async {
    if (name.trim().isEmpty) throw ArgumentError('Name is required');
    final db = await database;
    return db.insert(supplier ? 'suppliers' : 'customers', {
      'name': name.trim(), 'phone': phone?.trim(), 'address': address?.trim(), 'notes': notes?.trim(),
      'created_at': DateTime.now().toIso8601String(),
    });
  }

  Future<int> createDocument({
    required String kind,
    String documentType = 'standard',
    required String partyType,
    required int partyId,
    required String partyName,
    required int createdBy,
    int? stockLocationId,
    required List<Map<String, Object?>> lines,
  }) async {
    if (kind != 'receipt' && kind != 'issue') throw ArgumentError('Unsupported document kind');
    if (documentType != 'standard' && documentType != 'sale') throw ArgumentError('Unsupported document type');
    if (documentType == 'sale' && (kind != 'issue' || partyType != 'customer')) throw ArgumentError('Sales documents must be customer issues');
    if (lines.isEmpty) throw ArgumentError('Document must contain at least one line');
    final originDeviceId = (await DeviceIdentity.loadOrCreate()).deviceId;
    final db = await database;
    return db.transaction((txn) async {
      final now = DateTime.now().toIso8601String();
      final stamp = DateTime.now().microsecondsSinceEpoch;
      int? effectiveStockLocationId = stockLocationId;
      if (kind == 'receipt' && effectiveStockLocationId == null) {
        final defaults = await txn.query('stock_locations', columns:['id'],
          where:'code=? AND is_active=1', whereArgs:['COMMERCIAL_MAIN'], limit:1);
        if (defaults.isEmpty) throw StateError('Commercial stock location is not configured');
        effectiveStockLocationId = defaults.first['id'] as int;
      }
      if (effectiveStockLocationId != null) {
        final locationRows = await txn.query('stock_locations',
          where:'id=? AND is_active=1', whereArgs:[effectiveStockLocationId], limit:1);
        if (locationRows.isEmpty) throw StateError('Selected stock location is unavailable');
      }
      final docId = await txn.insert('documents', {
        'document_no': '${kind == 'receipt' ? 'RCV' : (documentType == 'sale' ? 'SAL' : 'ISS')}-$stamp',
        'kind': kind, 'document_type': documentType, 'status': 'draft', 'party_type': partyType,
        'party_id': partyId, 'party_name_snapshot': partyName,
        'stock_location_id':effectiveStockLocationId,
        'created_by': createdBy, 'created_at': now,
      });
      for (final line in lines) {
        final productId = line['product_id'] as int;
        final productRows = await txn.query('products', where: 'id=?', whereArgs: [productId], limit: 1);
        if (productRows.isEmpty) throw StateError('Product not found');
        final unitName = (line['unit_name'] as String?)?.trim() ?? '';
        final unitRows = await txn.query('product_units',
          where:'product_id=? AND unit_name=? AND is_active=1',
          whereArgs:[productId,unitName],limit:1);
        if(unitRows.isEmpty) throw StateError('Unit is not defined for this product: $unitName');
        // Supplier receipts may use any active unit defined for this product:
        // purchase carton, intermediate pack, or the base/small unit. Fractional
        // entered quantities (0.5 / 0.25) are valid and are converted using the
        // selected unit's factor snapshot below. The original unit and factor are
        // stored on the invoice line so later packaging edits cannot rewrite history.
        final factor = (unitRows.first['factor_to_base'] as num).toDouble();
        final qty = (line['quantity'] as num).toDouble();
        final enteredPrice = (line['unit_price_minor'] as num?)?.round() ?? 0;
        if (kind == 'receipt' && enteredPrice <= 0) {
          throw ArgumentError('Purchase price is required and must be greater than zero');
        }
        if (!qty.isFinite || qty <= 0 || !factor.isFinite || factor <= 0) {
          throw ArgumentError('Quantity and saved product unit must be valid');
        }
        final baseQty=convertToBaseQuantity(enteredQuantity:qty,factorToBase:factor);
        final lineId=await txn.insert('document_lines',{
          'document_id':docId,'product_id':productId,
          'product_name_snapshot':productRows.first['name'],
          'unit_name_snapshot':line['unit_name'],
          'entered_quantity':qty,'factor_to_base_snapshot':factor,'base_quantity':baseQty,
          'unit_price_minor':kind=='issue' ? (unitRows.first['sale_price_minor'] as num? ?? 0).round() : enteredPrice,
          'packaging_note':line['packaging_note'],'created_at':now,
        });
        if(kind=='receipt'){
          final supplied=line['expiry_splits'] as List<Map<String,Object?>>?;
          final splits=supplied==null||supplied.isEmpty
            ? <Map<String,Object?>>[{'expiry_date':null,'quantity':qty,'unit_name':line['unit_name'],'factor_to_base':factor}]
            : supplied;
          var sumBase=0.0;
          for(final split in splits){
            final splitQty=(split['quantity'] as num).toDouble();
            final splitFactor=factor;
            final splitUnit=unitName;
            final expiry=split['expiry_date'] as String?;
            if(!splitQty.isFinite||splitQty<=0) throw ArgumentError('Expiry split quantity must be positive');
            if(expiry!=null&&DateTime.tryParse(expiry)==null) throw ArgumentError('Expiry date must use YYYY-MM-DD');
            final splitBase=convertToBaseQuantity(enteredQuantity:splitQty,factorToBase:splitFactor);
            sumBase+=splitBase;
            await txn.insert('document_line_expiry_splits',{
              'document_line_id':lineId,'expiry_date':expiry,'entered_quantity':splitQty,
              'unit_name_snapshot':splitUnit,'factor_to_base_snapshot':splitFactor,
              'quantity_base':splitBase,'created_at':now,
            });
          }
          if((sumBase-baseQty).abs()>0.000001) throw ArgumentError('Expiry split quantities must equal the received line quantity');
        }
      }
      await _enqueueDocumentSnapshot(
        transaction: txn,
        documentId: docId,
        originDeviceId: originDeviceId,
        transactionType: 'document.draft_created',
        actorUserId: createdBy,
      );
      return docId;
    });
  }

  Future<void> submitDocument({required int documentId, required int userId}) async {
    final originDeviceId = (await DeviceIdentity.loadOrCreate()).deviceId;
    final db = await database;
    await db.transaction((txn) async {
      final rows = await txn.query('documents', where: 'id=?', whereArgs: [documentId], limit: 1);
      if (rows.isEmpty || rows.first['status'] != 'draft') {
        throw StateError('Only a draft document can be submitted');
      }
      final count = Sqflite.firstIntValue(await txn.rawQuery(
        'SELECT COUNT(*) FROM document_lines WHERE document_id=?', [documentId])) ?? 0;
      if (count == 0) throw StateError('Empty documents cannot be submitted');
      final current=rows.first;
      if(current['kind']=='return_in'||current['kind']=='return_out'){
        await _validateReturnDocument(txn,current,excludingDocumentId:documentId);
      }
      final now = DateTime.now().toIso8601String();
      await txn.update('documents', {'status':'pending_approval','submitted_at':now},
        where:'id=?', whereArgs:[documentId]);
      await txn.insert('approval_history', {
        'document_id':documentId, 'action':'submitted', 'actor_id':userId,
        'actor_name_snapshot':'User #$userId', 'created_at':now,
      });
      await _enqueueDocumentSnapshot(
        transaction: txn,
        documentId: documentId,
        originDeviceId: originDeviceId,
        transactionType: 'document.submitted',
        actorUserId: userId,
      );
    });
  }

  Future<List<Map<String, Object?>>> pendingDocuments() async {
    final db = await database;
    return db.query('documents', where:"status='pending_approval'",
      orderBy:'submitted_at ASC');
  }

  Future<void> rejectDocument({required int documentId, required int userId, required String reason}) async {
    if (reason.trim().isEmpty) throw ArgumentError('Rejection reason is required');
    final originDeviceId = (await DeviceIdentity.loadOrCreate()).deviceId;
    final db = await database;
    await db.transaction((txn) async {
      final rows = await txn.query('documents', where:'id=?', whereArgs:[documentId], limit:1);
      if (rows.isEmpty || rows.first['status'] != 'pending_approval') {
        throw StateError('Only pending documents can be rejected');
      }
      final now = DateTime.now().toIso8601String();
      await txn.update('documents', {'status':'rejected','rejection_reason':reason.trim()},
        where:'id=?', whereArgs:[documentId]);
      await txn.insert('approval_history', {
        'document_id':documentId, 'action':'rejected', 'actor_id':userId,
        'actor_name_snapshot':'User #$userId', 'notes':reason.trim(), 'created_at':now,
      });
      await _enqueueDocumentSnapshot(
        transaction: txn,
        documentId: documentId,
        originDeviceId: originDeviceId,
        transactionType: 'document.rejected',
        actorUserId: userId,
      );
    });
  }
}



extension WmsDailyReportsAndCancellation on WmsDatabase {
  Future<List<Map<String,Object?>>> reportPartyOptions(String reportType) async {
    final db=await database;
    if(reportType=='receipt'){
      return db.query('suppliers',columns:['id','name'],where:'is_active=1',orderBy:'name COLLATE NOCASE');
    }
    if(reportType=='sale'){
      return db.query('customers',columns:['id','name'],where:'is_active=1',orderBy:'name COLLATE NOCASE');
    }
    if(reportType=='issue'){
      return db.rawQuery("""
        SELECT DISTINCT party_name_snapshot AS name
        FROM documents
        WHERE kind='issue' AND document_type='standard'
          AND status='approved' AND COALESCE(party_name_snapshot,'')<>''
        ORDER BY name COLLATE NOCASE
      """);
    }
    throw ArgumentError('Unsupported report type');
  }

  Future<List<Map<String,Object?>>> periodDocumentReportLines({
    required DateTime from,
    required DateTime untilExclusive,
    required String reportType,
    String? partyName,
  }) async {
    if(!['issue','sale','receipt'].contains(reportType)) {
      throw ArgumentError('Unsupported report type');
    }
    final database=await this.database;
    final kind=reportType=='receipt'?'receipt':'issue';
    final clauses=<String>['d.kind=?',"d.status='approved'",'d.approved_at>=?','d.approved_at<?'];
    final args=<Object?>[kind,from.toIso8601String(),untilExclusive.toIso8601String()];
    if(reportType=='receipt') clauses.add("d.document_type<>'manufacturing_output'");
    if(reportType=='sale')clauses.add("d.document_type='sale'");
    if(reportType=='issue')clauses.add("d.document_type='standard'");
    if(partyName!=null && partyName.isNotEmpty){clauses.add('d.party_name_snapshot=?');args.add(partyName);}
    return database.rawQuery("""
      SELECT d.document_no,d.party_name_snapshot,d.approved_at,
        l.product_name_snapshot,l.entered_quantity,l.unit_name_snapshot,
        l.unit_price_minor,(l.entered_quantity*l.unit_price_minor) line_total_minor
      FROM documents d JOIN document_lines l ON l.document_id=d.id
      WHERE ${clauses.join(' AND ')}
      ORDER BY d.approved_at,d.id,l.id
    """,args);
  }

  Future<List<Map<String,Object?>>> periodDocumentReport({
    required DateTime from,
    required DateTime untilExclusive,
    required String reportType,
    String? partyName,
  }) async {
    if(!['issue','sale','receipt'].contains(reportType)) {
      throw ArgumentError('Unsupported report type');
    }
    final database=await this.database;
    final kind=reportType=='receipt'?'receipt':'issue';
    final clauses=<String>[
      'd.kind=?','d.status=\'approved\'','d.approved_at>=?','d.approved_at<?'
    ];
    final args=<Object?>[kind,from.toIso8601String(),untilExclusive.toIso8601String()];
    if(reportType=='receipt') clauses.add("d.document_type<>'manufacturing_output'");
    if(reportType=='sale') clauses.add("d.document_type='sale'");
    if(reportType=='issue') clauses.add("d.document_type='standard'");
    if(partyName!=null && partyName.isNotEmpty){
      clauses.add('d.party_name_snapshot=?');
      args.add(partyName);
    }
    return database.rawQuery("""
      SELECT d.id,d.document_no,d.kind,d.document_type,d.party_name_snapshot,
        d.approved_at,d.created_at,
        COALESCE(SUM(l.entered_quantity*l.unit_price_minor),0) total_minor,
        COALESCE(SUM(l.base_quantity),0) total_base,
        COUNT(l.id) line_count,
        COALESCE((SELECT SUM(rl.entered_quantity*rl.unit_price_minor)
          FROM documents rd JOIN document_lines rl ON rl.document_id=rd.id
          WHERE rd.reference_document_id=d.id AND rd.status='approved'
            AND rd.kind IN ('return_in','return_out')),0) returned_minor,
        COALESCE((SELECT COUNT(*) FROM documents rd
          WHERE rd.reference_document_id=d.id AND rd.status='approved'
            AND rd.kind IN ('return_in','return_out')),0) return_count
      FROM documents d
      LEFT JOIN document_lines l ON l.document_id=d.id
      WHERE ${clauses.join(' AND ')}
      GROUP BY d.id
      ORDER BY d.approved_at,d.id
    """,args);
  }

  Future<List<Map<String,Object?>>> dailyDocumentReport({
    required DateTime day,
    required String reportType,
  }) async {
    if (!['issue','sale','receipt'].contains(reportType)) {
      throw ArgumentError('Unsupported daily report type');
    }
    final db=await database;
    final start=DateTime(day.year,day.month,day.day).toIso8601String();
    final end=DateTime(day.year,day.month,day.day+1).toIso8601String();
    final kind=reportType=='receipt'?'receipt':'issue';
    final clauses=<String>["d.kind=?","d.status='approved'","d.approved_at>=?","d.approved_at<?"];
    final args=<Object?>[kind,start,end];
    if(reportType=='receipt') clauses.add("d.document_type<>'manufacturing_output'");
    if(reportType=='sale'){
      clauses.add("d.document_type='sale'");
    }else if(reportType=='issue'){
      clauses.add("d.document_type='standard'");
    }
    return db.rawQuery("""
      SELECT d.id,d.document_no,d.kind,d.document_type,d.party_name_snapshot,
        d.approved_at,d.created_at,
        COALESCE(SUM(l.entered_quantity*l.unit_price_minor),0) total_minor,
        COALESCE(SUM(l.base_quantity),0) total_base,
        COUNT(l.id) line_count
      FROM documents d
      LEFT JOIN document_lines l ON l.document_id=d.id
      WHERE ${clauses.join(' AND ')}
      GROUP BY d.id
      ORDER BY d.approved_at,d.id
    """,args);
  }

  Future<void> cancelApprovedDocument({
    required int documentId,
    required int userId,
    String? reason,
  }) async {
    final originDeviceId = (await DeviceIdentity.loadOrCreate()).deviceId;
    final db=await database;
    await db.transaction((txn) async {
      final docs=await txn.query('documents',where:'id=?',whereArgs:[documentId],limit:1);
      if(docs.isEmpty) throw StateError('Document not found');
      final source=docs.first;
      final kind=source['kind'] as String;
      if(source['status']!='approved' || !['receipt','issue'].contains(kind)){
        throw StateError('Only approved receipt, issue or sales invoices can be cancelled');
      }
      final sourceLines=await txn.query('document_lines',where:'document_id=?',whereArgs:[documentId],orderBy:'id');
      if(sourceLines.isEmpty) throw StateError('Invoice has no lines');
      for(final sourceLine in sourceLines){
        final linkedReturns=await txn.rawQuery("""
          SELECT COUNT(*) AS count FROM document_lines rl
          JOIN documents rd ON rd.id=rl.document_id
          WHERE rl.reference_document_line_id=?
            AND rd.kind IN ('return_in','return_out')
            AND rd.status IN ('pending_approval','approved')
        """,[sourceLine['id']]);
        if((linkedReturns.first['count'] as num).toInt()>0){
          throw StateError('Cancel or reject linked return documents before cancelling this invoice');
        }
      }
      final now=DateTime.now().toIso8601String();
      final reversalId=await txn.insert('documents',{
        'document_no':'REV-${source['document_no']}-${DateTime.now().microsecondsSinceEpoch}',
        'kind':'adjustment','document_type':source['document_type']??'standard',
        'status':'approved','party_type':source['party_type'],
        'party_id':source['party_id'],'party_name_snapshot':source['party_name_snapshot'],
        'notes':'Automatic stock reversal for cancelled invoice ${source['document_no']}. ${(reason??'').trim()}',
        'reference_document_id':documentId,'created_by':userId,
        'created_at':now,'submitted_at':now,'approved_by':userId,'approved_at':now,
      });
      for(final line in sourceLines){
        final originalMovements=await txn.query('stock_movements',
          where:'document_line_id=?',whereArgs:[line['id']],limit:1);
        if(originalMovements.isEmpty) throw StateError('Original stock movement is missing for invoice line ${line['id']}');
        final originalMovement=originalMovements.first;
        final allocations=await txn.query('stock_movement_allocations',
          where:'stock_movement_id=?',whereArgs:[originalMovement['id']],orderBy:'id');
        if(allocations.isEmpty) throw StateError('Original stock batch allocations are missing');
        final direction=kind=='issue'?'IN':'OUT';
        if(kind=='receipt'){
          var availableTotal=0.0;
          for(final allocation in allocations){
            final rows=await txn.rawQuery("""
              SELECT b.received_quantity_base-COALESCE((
                SELECT SUM(CASE
                  WHEN sm.direction='OUT' THEN a.quantity_base
                  WHEN sm.direction='IN' AND sd.kind IN ('return_in','adjustment') THEN -a.quantity_base
                  ELSE 0 END)
                FROM stock_movement_allocations a
                JOIN stock_movements sm ON sm.id=a.stock_movement_id
                JOIN documents sd ON sd.id=sm.document_id
                WHERE a.batch_id=b.id
              ),0) available_base
              FROM stock_batches b WHERE b.id=?
            """,[allocation['batch_id']]);
            if(rows.isNotEmpty) availableTotal+=(rows.first['available_base'] as num).toDouble();
          }
          final required=(line['base_quantity'] as num).toDouble();
          if(availableTotal+0.000001<required){
            throw StateError('Cannot cancel receipt: some received goods have already been issued or returned to supplier');
          }
        }
        final reversalLineId=await txn.insert('document_lines',{
          'document_id':reversalId,'product_id':line['product_id'],
          'product_name_snapshot':line['product_name_snapshot'],
          'unit_name_snapshot':line['unit_name_snapshot'],
          'entered_quantity':line['entered_quantity'],
          'factor_to_base_snapshot':line['factor_to_base_snapshot'],
          'base_quantity':line['base_quantity'],
          'unit_price_minor':line['unit_price_minor'],
          'packaging_note':'Cancellation reversal',
          'created_at':now,'reference_document_line_id':line['id'],
        });
        final movementId=await txn.insert('stock_movements',{
          'document_id':reversalId,'document_line_id':reversalLineId,
          'product_id':line['product_id'],'direction':direction,
          'quantity_base':line['base_quantity'],'created_by':userId,'created_at':now,
        });
        for(final allocation in allocations){
          await txn.insert('stock_movement_allocations',{
            'stock_movement_id':movementId,'batch_id':allocation['batch_id'],
            'quantity_base':allocation['quantity_base'],
            'entered_quantity':allocation['entered_quantity'],
            'unit_name_snapshot':allocation['unit_name_snapshot'],
            'factor_to_base_snapshot':allocation['factor_to_base_snapshot'],
          });
        }
      }
      await txn.update('documents',{
        'status':'cancelled','rejection_reason':(reason??'').trim().isEmpty?'Cancelled by user':reason!.trim(),
      },where:'id=?',whereArgs:[documentId]);
      await txn.insert('approval_history',{
        'document_id':documentId,'action':'cancelled','actor_id':userId,
        'actor_name_snapshot':'User #$userId',
        'notes':(reason??'').trim().isEmpty?'Invoice cancelled; stock reversed in document #$reversalId':reason!.trim(),
        'created_at':now,
      });
      await txn.insert('audit_log',{
        'entity_type':'document','entity_id':documentId,'action':'cancelled',
        'actor_id':userId,'details':'Stock reversal document #$reversalId created',
        'created_at':now,
      });
      await _enqueueDocumentSnapshot(
        transaction: txn,
        documentId: reversalId,
        originDeviceId: originDeviceId,
        transactionType: 'document.reversal_created',
        actorUserId: userId,
      );
      await _enqueueDocumentSnapshot(
        transaction: txn,
        documentId: documentId,
        originDeviceId: originDeviceId,
        transactionType: 'document.cancelled',
        actorUserId: userId,
      );
    });
  }
}

extension WmsStockTraceability on WmsDatabase {
  Future<List<Map<String,Object?>>> productBatchBalances(int productId) async {
    final db=await database;
    return db.rawQuery("""
      SELECT b.*,b.received_quantity_base-COALESCE((
        SELECT SUM(CASE WHEN m.direction='OUT' THEN a.quantity_base WHEN m.direction='IN' AND d.kind IN ('return_in','adjustment') THEN -a.quantity_base ELSE 0 END) FROM stock_movement_allocations a
        JOIN stock_movements m ON m.id=a.stock_movement_id
        JOIN documents d ON d.id=m.document_id
        WHERE a.batch_id=b.id
      ),0) remaining_quantity_base
      FROM stock_batches b WHERE b.product_id=?
      ORDER BY CASE WHEN b.expiry_date IS NULL THEN 1 ELSE 0 END,
        b.expiry_date ASC,b.created_at ASC,b.id ASC
    """,[productId]);
  }

  Future<List<Map<String,Object?>>> productMovementHistory(int productId) async {
    final db=await database;
    return db.rawQuery("""
      SELECT m.id movement_id,m.direction,m.quantity_base,m.created_at,d.document_no,d.kind,
        l.entered_quantity,l.unit_name_snapshot,l.factor_to_base_snapshot,l.product_name_snapshot,
        a.entered_quantity allocated_quantity,a.unit_name_snapshot allocated_unit,
        a.quantity_base allocated_base_quantity,b.expiry_date,b.id batch_id
      FROM stock_movements m JOIN documents d ON d.id=m.document_id
      JOIN document_lines l ON l.id=m.document_line_id
      LEFT JOIN stock_movement_allocations a ON a.stock_movement_id=m.id
      LEFT JOIN stock_batches b ON b.id=a.batch_id
      WHERE m.product_id=? ORDER BY m.created_at,m.id,a.id
    """,[productId]);
  }
}

extension WmsDeliveryOperations on WmsDatabase {
  Future<List<Map<String, Object?>>> awaitingDeliveryDocuments() async {
    final db = await database;
    return db.query('documents',
      where: "kind='issue' AND document_type='standard' AND status='approved' AND delivery_status='awaiting_delivery'",
      orderBy: 'approved_at ASC');
  }
}

extension WmsProductMaintenance on WmsDatabase {
  Future<void> updateProduct({
    required int productId,
    required String name,
    required int purchasePriceMinor,
    required int issuePriceMinor,
    String? code,
    String? category,
    List<String> aliases = const [],
  }) async {
    if (name.trim().isEmpty) throw ArgumentError('Product name is required');
    final db = await database;
    await db.transaction((txn) async {
      final before = await txn.query('products', where:'id=?', whereArgs:[productId], limit:1);
      if (before.isEmpty) throw StateError('Product not found');
      final now = DateTime.now().toIso8601String();
      await txn.update('products', {
        'name':name.trim(),
        'code':code?.trim().isEmpty == true ? null : code?.trim(),
        'category':category?.trim().isEmpty == true ? null : category?.trim(),
        'purchase_price_minor':purchasePriceMinor,
        'issue_price_minor':issuePriceMinor,
        'is_active':0,
        'approval_status':'pending',
        'approved_by':null,
        'approved_at':null,
        'rejection_reason':null,
        'updated_at':now,
      }, where:'id=?', whereArgs:[productId]);
      await txn.delete('product_aliases', where:'product_id=?', whereArgs:[productId]);
      final seenAliases = <String>{name.trim().toLowerCase()};
      for (final rawAlias in aliases) {
        final alias = rawAlias.trim();
        if (alias.isEmpty || !seenAliases.add(alias.toLowerCase())) continue;
        await txn.insert('product_aliases', {
          'product_id':productId, 'alias':alias, 'created_at':now,
        }, conflictAlgorithm:ConflictAlgorithm.ignore);
      }
      await txn.insert('audit_log', {
        'entity_type':'product','entity_id':productId,'action':'updated',
        'actor_id':1,
        'details':'Product details changed; approval required again',
        'created_at':now,
      });
    });
  }
}


extension WmsFinanceAndHistory on WmsDatabase {
  Future<List<Map<String, Object?>>> listDocuments({String? kind, String? documentType, int? partyId}) async {
    final db = await database;
    final clauses = <String>[];
    final args = <Object?>[];
    if (kind != null) { clauses.add('d.kind=?'); args.add(kind); }
    if (documentType != null) { clauses.add('d.document_type=?'); args.add(documentType); }
    if (partyId != null) { clauses.add('d.party_id=?'); args.add(partyId); }
    return db.rawQuery('''
      SELECT d.*,
        COALESCE((SELECT SUM(l.entered_quantity*l.unit_price_minor)
          FROM document_lines l WHERE l.document_id=d.id),0) AS total_minor,
        (SELECT COUNT(*) FROM document_lines l WHERE l.document_id=d.id) AS line_count
      FROM documents d
      ${clauses.isEmpty ? '' : 'WHERE ${clauses.join(' AND ')}'}
      ORDER BY d.created_at DESC
    ''', args);
  }

  Future<List<Map<String,Object?>>> returnableDocumentLines(int originalDocumentId) async {
    final db=await database;
    final docs=await db.query('documents',where:'id=? AND status=? AND kind IN (?,?)',
      whereArgs:[originalDocumentId,'approved','receipt','issue'],limit:1);
    if(docs.isEmpty) throw StateError('Only approved receipt or issue documents can be returned');
    return db.rawQuery("""
      SELECT l.*,
        COALESCE(SUM(CASE WHEN rd.status IN ('pending_approval','approved') THEN rl.base_quantity ELSE 0 END),0) AS returned_base,
        MAX(0,l.base_quantity-COALESCE(SUM(CASE WHEN rd.status IN ('pending_approval','approved') THEN rl.base_quantity ELSE 0 END),0)) AS remaining_base
      FROM document_lines l
      LEFT JOIN document_lines rl ON rl.reference_document_line_id=l.id
      LEFT JOIN documents rd ON rd.id=rl.document_id AND rd.kind IN ('return_in','return_out')
      WHERE l.document_id=?
      GROUP BY l.id
      ORDER BY l.id
    """,[originalDocumentId]);
  }

  Future<Map<String, Object?>> documentDetails(int documentId) async {
    final db = await database;
    final docs = await db.rawQuery('''
      SELECT d.*, COALESCE((SELECT SUM(l.entered_quantity*l.unit_price_minor)
      FROM document_lines l WHERE l.document_id=d.id),0) AS total_minor
      FROM documents d WHERE d.id=?
    ''', [documentId]);
    if (docs.isEmpty) throw StateError('Document not found');
    final lines = await db.query('document_lines', where:'document_id=?',
      whereArgs:[documentId], orderBy:'id');
    return {'document':docs.first, 'lines':lines};
  }

  Future<void> addCustomerPayment({
    required int customerId, required int amountMinor,
    required String paymentDate, required String dueMonth, String method='cash',
    String? referenceNo, String? notes, int userId=1,
  }) async {
    if (amountMinor <= 0) throw ArgumentError('Payment must be positive');
    final originDeviceId = (await DeviceIdentity.loadOrCreate()).deviceId;
    final db = await database;
    await db.transaction((txn) async {
      final customer = await txn.query('customers', where:'id=?', whereArgs:[customerId], limit:1);
      if (customer.isEmpty) throw StateError('Customer not found');
      final now = DateTime.now().toIso8601String();
      final id = await txn.insert('customer_payments', {
        'customer_id':customerId, 'amount_minor':amountMinor,
        'payment_date':paymentDate, 'payment_method':method,
        'reference_no':referenceNo, 'notes':notes, 'due_month':dueMonth,
        'created_by':userId, 'created_at':now,
      });
      await txn.insert('audit_log', {
        'entity_type':'customer_payment','entity_id':id,'action':'created',
        'actor_id':userId,'details':'Customer payment recorded',
        'created_at':now,
      });
      await _enqueuePartyPaymentSnapshot(
        transaction: txn,
        paymentId: id,
        partyTable: 'customers',
        partyId: customerId,
        originDeviceId: originDeviceId,
        actorUserId: userId,
        transactionType: 'payment.customer_recorded',
      );
    });
  }

  Future<void> addSupplierPayment({
    required int supplierId, required int amountMinor,
    required String paymentDate, String method='cash',
    String? referenceNo, String? notes, int userId=1,
  }) async {
    if (amountMinor <= 0) throw ArgumentError('Payment must be positive');
    final originDeviceId = (await DeviceIdentity.loadOrCreate()).deviceId;
    final db = await database;
    await db.transaction((txn) async {
      final supplier = await txn.query('suppliers', where:'id=?', whereArgs:[supplierId], limit:1);
      if (supplier.isEmpty) throw StateError('Supplier not found');
      final now = DateTime.now().toIso8601String();
      final id = await txn.insert('supplier_payments', {
        'supplier_id':supplierId, 'amount_minor':amountMinor,
        'payment_date':paymentDate, 'payment_method':method,
        'reference_no':referenceNo, 'notes':notes,
        'created_by':userId, 'created_at':now,
      });
      await txn.insert('audit_log', {
        'entity_type':'supplier_payment','entity_id':id,'action':'created',
        'actor_id':userId,'details':'Supplier payment recorded',
        'created_at':now,
      });
      await _enqueuePartyPaymentSnapshot(
        transaction: txn,
        paymentId: id,
        partyTable: 'suppliers',
        partyId: supplierId,
        originDeviceId: originDeviceId,
        actorUserId: userId,
        transactionType: 'payment.supplier_recorded',
      );
    });
  }

  Future<Map<String, Object?>> supplierStatement(int supplierId) async {
    final db = await database;
    final partyRows = await db.query('suppliers', where:'id=?', whereArgs:[supplierId], limit:1);
    if (partyRows.isEmpty) throw StateError('Supplier not found');
    final docs = await db.rawQuery("""
      SELECT d.id,d.document_no,d.created_at AS entry_date,d.status,
        d.party_name_snapshot,
        CASE WHEN d.kind='return_out' THEN COALESCE(SUM(l.entered_quantity*l.unit_price_minor),0) ELSE 0 END AS debit_minor,
        CASE WHEN d.kind='receipt' THEN COALESCE(SUM(l.entered_quantity*l.unit_price_minor),0) ELSE 0 END AS credit_minor,
        d.kind AS entry_type
      FROM documents d JOIN document_lines l ON l.document_id=d.id
      WHERE d.kind IN ('receipt','return_out') AND d.status='approved'
        AND d.party_type='supplier' AND d.party_id=?
      GROUP BY d.id
    """, [supplierId]);
    final payments = await db.rawQuery("""
      SELECT id, 'PAY-'||id AS document_no, payment_date AS entry_date,
        'recorded' AS status, '' AS party_name_snapshot,
        amount_minor AS debit_minor, 0 AS credit_minor,
        'payment' AS entry_type, payment_method, reference_no, notes
      FROM supplier_payments WHERE supplier_id=?
    """, [supplierId]);
    final entries = [...docs, ...payments]
      ..sort((a,b) => '${a['entry_date']}'.compareTo('${b['entry_date']}'));
    var balance = 0;
    final ledger = <Map<String,Object?>>[];
    for (final entry in entries) {
      balance += (entry['credit_minor'] as num).round();
      balance -= (entry['debit_minor'] as num).round();
      ledger.add({...entry, 'balance_minor':balance});
    }
    return {
      'supplier':partyRows.first,
      'entries':ledger,
      'total_debit_minor':docs.fold<int>(0,(s,e)=>s+(e['debit_minor'] as num).round()),
      'total_returned_minor':docs.fold<int>(0,(s,e)=>s+(e['credit_minor'] as num).round()),
      'total_paid_minor':payments.fold<int>(0,(s,e)=>s+(e['credit_minor'] as num).round()),
      'balance_minor':balance,
    };
  }

  Future<Map<String, Object?>> customerStatement(int customerId) async {
    final db = await database;
    final customerRows = await db.query('customers', where:'id=?', whereArgs:[customerId], limit:1);
    if (customerRows.isEmpty) throw StateError('Customer not found');
    final docs = await db.rawQuery("""
      SELECT d.id,d.document_no,d.created_at AS entry_date,d.status,
        d.party_name_snapshot,d.document_type,
        CASE WHEN d.kind='issue' THEN COALESCE(SUM(l.entered_quantity*l.unit_price_minor),0) ELSE 0 END AS debit_minor,
        CASE WHEN d.kind='return_in' THEN COALESCE(SUM(l.entered_quantity*l.unit_price_minor),0) ELSE 0 END AS credit_minor,
        d.kind AS entry_type
      FROM documents d JOIN document_lines l ON l.document_id=d.id
      WHERE d.kind IN ('issue','return_in') AND d.status='approved'
        AND d.party_type='customer' AND d.party_id=?
      GROUP BY d.id
    """, [customerId]);
    final payments = await db.rawQuery("""
      SELECT id, 'PAY-'||id AS document_no, payment_date AS entry_date,
        'recorded' AS status, '' AS party_name_snapshot,
        0 AS debit_minor, amount_minor AS credit_minor,
        'payment' AS entry_type, payment_method, reference_no, notes
      FROM customer_payments WHERE customer_id=?
    """, [customerId]);
    final entries = [...docs, ...payments]
      ..sort((a,b) => '${a['entry_date']}'.compareTo('${b['entry_date']}'));
    var balance = 0;
    final ledger = <Map<String,Object?>>[];
    for (final entry in entries) {
      balance += (entry['debit_minor'] as num).round();
      balance -= (entry['credit_minor'] as num).round();
      ledger.add({...entry, 'balance_minor':balance});
    }
    return {
      'customer':customerRows.first,
      'entries':ledger,
      'total_debit_minor':docs.fold<int>(0,(s,e)=>s+(e['debit_minor'] as num).round()),
      'total_returned_minor':docs.fold<int>(0,(s,e)=>s+(e['credit_minor'] as num).round()),
      'total_paid_minor':payments.fold<int>(0,(s,e)=>s+(e['credit_minor'] as num).round()),
      'balance_minor':balance,
    };
  }

  Future<void> updateParty({
    required String table, required int id, required String name, String? phone, String? address, String? notes,
  }) async {
    if (table!='customers' && table!='suppliers') throw ArgumentError('Unsupported party table');
    if (name.trim().isEmpty) throw ArgumentError('Name is required');
    final db=await database;
    await db.transaction((txn) async {
      final rows=await txn.query(table,where:'id=?',whereArgs:[id],limit:1);
      if(rows.isEmpty) throw StateError('Record not found');
      await txn.update(table,{'name':name.trim(),'phone':phone?.trim(),'address':address?.trim(),'notes':notes?.trim()},
        where:'id=?',whereArgs:[id]);
      await txn.insert('audit_log',{
        'entity_type':table.substring(0,table.length-1),'entity_id':id,
        'action':'updated','actor_id':1,'details':'Name, phone, address or notes updated',
        'created_at':DateTime.now().toIso8601String(),
      });
    });
  }

  Future<void> archiveParty({required String table, required int id}) async {
    if (table!='customers' && table!='suppliers') throw ArgumentError('Unsupported party table');
    final db=await database;
    await db.update(table,{'is_active':0},where:'id=?',whereArgs:[id]);
  }

  Future<void> archiveProduct(int productId) async {
    final db=await database;
    await db.transaction((txn) async {
      final rows=await txn.query('products',where:'id=?',whereArgs:[productId],limit:1);
      if(rows.isEmpty) throw StateError('Product not found');
      await txn.update('products',{'is_active':0,'updated_at':DateTime.now().toIso8601String()},
        where:'id=?',whereArgs:[productId]);
      await txn.insert('audit_log',{
        'entity_type':'product','entity_id':productId,'action':'archived',
        'actor_id':1,'details':'Product hidden from active catalogue; history preserved',
        'created_at':DateTime.now().toIso8601String(),
      });
    });
  }
}

extension WmsCompanyProfile on WmsDatabase {
  Future<Map<String, String>> companyProfile() async {
    final db = await database;
    final rows = await db.query('app_settings');
    final values = <String, String>{};
    for (final row in rows) {
      values[row['setting_key'] as String] = row['setting_value'] as String;
    }
    return {
      'company_name': values['company_name'] ?? '',
      'company_phone': values['company_phone'] ?? '',
      'company_email': values['company_email'] ?? '',
      'company_country': values['company_country'] ?? '',
      'company_city': values['company_city'] ?? '',
      'company_area': values['company_area'] ?? '',
      'company_address': values['company_address'] ?? '',
      'company_website': values['company_website'] ?? '',
      'company_registration': values['company_registration'] ?? '',
      'company_logo_base64': values['company_logo_base64'] ?? '',
    };
  }

  Future<void> saveCompanyProfile(Map<String, String> profile) async {
    final name = (profile['company_name'] ?? '').trim();
    if (name.isEmpty) throw ArgumentError('Company name is required');
    const allowed = {
      'company_name', 'company_phone', 'company_email', 'company_country',
      'company_city', 'company_area', 'company_address', 'company_website',
      'company_registration', 'company_logo_base64',
    };
    final db = await database;
    await db.transaction((txn) async {
      for (final entry in profile.entries) {
        if (!allowed.contains(entry.key)) continue;
        await txn.insert(
          'app_settings',
          {'setting_key': entry.key, 'setting_value': entry.value.trim()},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

}



extension WmsCurrencySettings on WmsDatabase {
  /// Currency becomes immutable after the first approved financial document
  /// or recorded supplier/customer payment.
  Future<bool> isCurrencyConfigurationLocked() async {
    final db = await database;
    final rows = await db.rawQuery("""
      SELECT
        (SELECT COUNT(*) FROM documents
          WHERE status='approved' AND kind IN ('receipt','issue','return_in','return_out')) +
        (SELECT COUNT(*) FROM customer_payments) +
        (SELECT COUNT(*) FROM supplier_payments) AS activity_count
    """);
    return ((rows.first['activity_count'] as num?)?.toInt() ?? 0) > 0;
  }

  Future<Map<String, String>> currencyConfiguration() async {
    final db = await database;
    final rows = await db.query('app_settings',
      where: "setting_key IN ('currency','currency_country','currency_minor_digits')");
    final values = <String, String>{
      for (final row in rows)
        row['setting_key'] as String: row['setting_value'] as String,
    };
    return {
      'currency': values['currency'] ?? '',
      'country': values['currency_country'] ?? '',
      'minor_digits': values['currency_minor_digits'] ?? '2',
    };
  }

  Future<void> saveCurrencyConfiguration({
    required String country,
    required String currencyCode,
    required int minorDigits,
  }) async {
    final normalizedCode = currencyCode.trim().toUpperCase();
    if (country.trim().isEmpty ||
        !RegExp(r'^[A-Z]{3}$').hasMatch(normalizedCode) ||
        minorDigits < 0 || minorDigits > 3) {
      throw ArgumentError('Invalid country or currency configuration');
    }
    final db = await database;
    await db.transaction((txn) async {
      final existing = await txn.query('app_settings',
        where: "setting_key IN ('currency','currency_country','currency_minor_digits')");
      final values = <String, String>{
        for (final row in existing)
          row['setting_key'] as String: row['setting_value'] as String,
      };
      final oldCode = values['currency'] ?? '';
      final oldDigits = int.tryParse(values['currency_minor_digits'] ?? '2') ?? 2;
      final lockedRows = await txn.rawQuery("""
        SELECT
          (SELECT COUNT(*) FROM documents
            WHERE status='approved' AND kind IN ('receipt','issue','return_in','return_out')) +
          (SELECT COUNT(*) FROM customer_payments) +
          (SELECT COUNT(*) FROM supplier_payments) AS activity_count
      """);
      final locked = ((lockedRows.first['activity_count'] as num?)?.toInt() ?? 0) > 0;
      if (locked && (oldCode != normalizedCode || oldDigits != minorDigits)) {
        throw StateError('Currency is locked after the first approved invoice or payment');
      }
      for (final entry in <String, String>{
        'currency': normalizedCode,
        'currency_country': country.trim(),
        'currency_minor_digits': minorDigits.toString(),
      }.entries) {
        await txn.insert('app_settings', {
          'setting_key': entry.key,
          'setting_value': entry.value,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    });
  }
}


extension WmsInitialSetup on WmsDatabase {
  Future<bool> isInitialSetupComplete() async {
    final db = await database;
    final rows = await db.query('app_settings',
      columns: ['setting_value'],
      where: "setting_key='organization_setup_complete'",
      limit: 1);
    if (rows.isNotEmpty && rows.first['setting_value'] == '1') return true;

    // Preserve existing installations: if the organization and currency were
    // already configured before this first-run wizard was introduced, do not
    // force the user through setup again after updating the APK.
    final legacy = await db.query('app_settings',
      columns: ['setting_key', 'setting_value'],
      where: "setting_key IN ('company_name','currency')",
    );
    final values = <String, String>{
      for (final row in legacy)
        row['setting_key'] as String: row['setting_value'] as String,
    };
    if ((values['company_name'] ?? '').trim().isNotEmpty &&
        (values['currency'] ?? '').trim().isNotEmpty) {
      await db.insert('app_settings', {
        'setting_key': 'organization_setup_complete',
        'setting_value': '1',
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      return true;
    }
    return false;
  }

  Future<void> completeInitialSetup({
    required String language,
    required String countryName,
    required String countryCode,
    required String currencyCode,
    required int minorDigits,
    required Map<String, String> companyProfile,
  }) async {
    final normalizedCurrency = currencyCode.trim().toUpperCase();
    final normalizedCountryCode = countryCode.trim().toUpperCase();
    if (!{'ar', 'en', 'fr'}.contains(language) ||
        countryName.trim().isEmpty ||
        !RegExp(r'^[A-Z]{2}$').hasMatch(normalizedCountryCode) ||
        !RegExp(r'^[A-Z]{3}$').hasMatch(normalizedCurrency) ||
        minorDigits < 0 || minorDigits > 3 ||
        (companyProfile['company_name'] ?? '').trim().isEmpty) {
      throw ArgumentError('Complete all required organization and currency settings');
    }
    const allowedCompanyKeys = {
      'company_name', 'company_phone', 'company_email', 'company_country',
      'company_city', 'company_area', 'company_address', 'company_website',
      'company_registration', 'company_logo_base64',
    };
    final db = await database;
    await db.transaction((txn) async {
      final completed = await txn.query('app_settings',
        columns: ['setting_value'],
        where: "setting_key='organization_setup_complete'",
        limit: 1);
      if (completed.isNotEmpty && completed.first['setting_value'] == '1') {
        throw StateError('Initial organization setup has already been completed');
      }
      final values = <String, String>{
        'language': language,
        'currency': normalizedCurrency,
        'currency_country': countryName.trim(),
        'currency_minor_digits': minorDigits.toString(),
        'money_storage_scale': '1000',
        'country_iso2': normalizedCountryCode,
        'company_country': countryName.trim(),
        'organization_setup_complete': '1',
      };
      for (final entry in companyProfile.entries) {
        if (allowedCompanyKeys.contains(entry.key)) {
          values[entry.key] = entry.value.trim();
        }
      }
      for (final entry in values.entries) {
        await txn.insert('app_settings', {
          'setting_key': entry.key,
          'setting_value': entry.value,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    });
  }
}


extension WmsBulkReceiptApproval on WmsDatabase {
  /// Approves selected pending receipt invoices one by one. Each invoice is
  /// posted atomically by approveDocument; failures are returned per invoice
  /// so the user can see partial success without losing the remaining queue.
  Future<Map<int,String?>> approvePendingReceiptDocuments({
    required List<int> documentIds,
    required int approverId,
  }) async {
    final results = <int,String?>{};
    final uniqueIds = documentIds.toSet().toList();
    for (final id in uniqueIds) {
      try {
        final db = await database;
        final rows = await db.query('documents',
          columns: ['id','kind','status'],
          where: 'id=?', whereArgs: [id], limit: 1);
        if (rows.isEmpty || rows.first['kind'] != 'receipt' || rows.first['status'] != 'pending_approval') {
          throw StateError('Only pending receipt invoices can be approved in this batch');
        }
        await approveDocument(documentId: id, approverId: approverId);
        results[id] = null;
      } catch (error) {
        results[id] = error.toString();
      }
    }
    return results;
  }
}
