import 'package:sqflite/sqflite.dart';

/// Supply-chain master data and planning records.
/// Operational stock remains exclusively in the existing WMS ledger.
Future<void> createSupplyChainSchema(DatabaseExecutor db) async {
  const statements = <String>[
    '''CREATE TABLE IF NOT EXISTS manufacturers (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      name TEXT NOT NULL COLLATE NOCASE,
      country_of_origin TEXT,
      manufacturing_country TEXT,
      city TEXT,
      address TEXT,
      phone TEXT,
      email TEXT,
      website TEXT,
      notes TEXT,
      is_active INTEGER NOT NULL DEFAULT 1 CHECK(is_active IN (0,1)),
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL
    )''',
    '''CREATE TABLE IF NOT EXISTS brands (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      name TEXT NOT NULL COLLATE NOCASE UNIQUE,
      description TEXT,
      is_active INTEGER NOT NULL DEFAULT 1 CHECK(is_active IN (0,1)),
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL
    )''',
    '''CREATE TABLE IF NOT EXISTS manufacturer_products (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      manufacturer_id INTEGER NOT NULL REFERENCES manufacturers(id) ON DELETE RESTRICT,
      product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
      brand_id INTEGER REFERENCES brands(id) ON DELETE SET NULL,
      product_code_at_factory TEXT,
      notes TEXT,
      is_primary INTEGER NOT NULL DEFAULT 0 CHECK(is_primary IN (0,1)),
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      UNIQUE(manufacturer_id, product_id, brand_id)
    )''',
    '''CREATE TABLE IF NOT EXISTS manufacturing_runs (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      manufacturer_product_id INTEGER NOT NULL REFERENCES manufacturer_products(id) ON DELETE RESTRICT,
      lot_number TEXT NOT NULL,
      manufacture_date TEXT NOT NULL,
      expiry_date TEXT,
      production_quantity REAL CHECK(production_quantity >= 0),
      production_unit TEXT,
      source_reference TEXT,
      notes TEXT,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      CHECK(expiry_date IS NULL OR expiry_date >= manufacture_date),
      UNIQUE(manufacturer_product_id, lot_number)
    )''',
    '''CREATE TABLE IF NOT EXISTS supplier_manufacturer_products (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      supplier_id INTEGER NOT NULL REFERENCES suppliers(id) ON DELETE RESTRICT,
      manufacturer_product_id INTEGER NOT NULL REFERENCES manufacturer_products(id) ON DELETE RESTRICT,
      supplier_item_code TEXT,
      is_preferred INTEGER NOT NULL DEFAULT 0 CHECK(is_preferred IN (0,1)),
      notes TEXT,
      created_at TEXT NOT NULL,
      UNIQUE(supplier_id, manufacturer_product_id)
    )''',
    '''CREATE TABLE IF NOT EXISTS supplier_term_history (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      supplier_id INTEGER NOT NULL REFERENCES suppliers(id) ON DELETE RESTRICT,
      product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
      effective_from TEXT NOT NULL,
      quoted_unit_cost_minor INTEGER CHECK(quoted_unit_cost_minor >= 0),
      currency_code TEXT,
      lead_time_days INTEGER CHECK(lead_time_days >= 0),
      minimum_order_quantity_base REAL CHECK(minimum_order_quantity_base > 0),
      source_reference TEXT,
      notes TEXT,
      created_at TEXT NOT NULL
    )''',
    '''CREATE TABLE IF NOT EXISTS supply_plans (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      plan_number TEXT NOT NULL UNIQUE,
      plan_date TEXT NOT NULL,
      period_start TEXT,
      period_end TEXT,
      status TEXT NOT NULL DEFAULT 'draft'
        CHECK(status IN ('draft','under_review','approved','rejected','converted','cancelled')),
      planning_method TEXT NOT NULL DEFAULT 'manual'
        CHECK(planning_method IN ('manual','reorder_point','forecast','hybrid')),
      currency_code TEXT,
      total_estimated_cost_minor INTEGER NOT NULL DEFAULT 0 CHECK(total_estimated_cost_minor >= 0),
      notes TEXT,
      created_by INTEGER REFERENCES users(id) ON DELETE SET NULL,
      reviewed_by INTEGER REFERENCES users(id) ON DELETE SET NULL,
      approved_by INTEGER REFERENCES users(id) ON DELETE SET NULL,
      approved_at TEXT,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      CHECK(period_end IS NULL OR period_start IS NULL OR period_end >= period_start)
    )''',
    '''CREATE TABLE IF NOT EXISTS supply_plan_lines (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      plan_id INTEGER NOT NULL REFERENCES supply_plans(id) ON DELETE CASCADE,
      product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
      supplier_id INTEGER REFERENCES suppliers(id) ON DELETE RESTRICT,
      manufacturer_product_id INTEGER REFERENCES manufacturer_products(id) ON DELETE RESTRICT,
      recommended_quantity_base REAL NOT NULL CHECK(recommended_quantity_base >= 0),
      approved_quantity_base REAL CHECK(approved_quantity_base >= 0),
      estimated_unit_cost_minor INTEGER CHECK(estimated_unit_cost_minor >= 0),
      currency_code TEXT,
      lead_time_days INTEGER CHECK(lead_time_days >= 0),
      available_stock_snapshot REAL,
      inbound_quantity_snapshot REAL,
      safety_stock_snapshot REAL,
      demand_rate_snapshot REAL,
      recommendation_reason TEXT,
      line_status TEXT NOT NULL DEFAULT 'proposed'
        CHECK(line_status IN ('proposed','accepted','modified','rejected','ordered','received')),
      notes TEXT,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL
    )''',
    '''CREATE TABLE IF NOT EXISTS supply_plan_approvals (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      plan_id INTEGER NOT NULL REFERENCES supply_plans(id) ON DELETE RESTRICT,
      action TEXT NOT NULL CHECK(action IN ('submitted','reviewed','approved','rejected','cancelled')),
      actor_id INTEGER REFERENCES users(id) ON DELETE SET NULL,
      notes TEXT,
      created_at TEXT NOT NULL
    )''',
    'CREATE INDEX IF NOT EXISTS idx_manufacturer_products_product ON manufacturer_products(product_id, manufacturer_id)',
    'CREATE INDEX IF NOT EXISTS idx_manufacturing_runs_product_date ON manufacturing_runs(manufacturer_product_id, manufacture_date)',
    'CREATE INDEX IF NOT EXISTS idx_manufacturing_runs_lot ON manufacturing_runs(lot_number)',
    'CREATE INDEX IF NOT EXISTS idx_supplier_manufacturer_supplier ON supplier_manufacturer_products(supplier_id, manufacturer_product_id)',
    'CREATE INDEX IF NOT EXISTS idx_supplier_term_history_product_date ON supplier_term_history(supplier_id, product_id, effective_from)',
    'CREATE INDEX IF NOT EXISTS idx_supply_plans_status_date ON supply_plans(status, plan_date)',
    'CREATE INDEX IF NOT EXISTS idx_supply_plan_lines_product ON supply_plan_lines(product_id, plan_id)',
  ];
  for (final statement in statements) {
    await db.execute(statement);
  }

  const permissions = <Map<String, String>>[
    {'permission_key': 'supply_chain.view', 'label_ar': 'عرض تحليل سلسلة التوريد', 'module': 'سلسلة التوريد'},
    {'permission_key': 'supply_chain.manufacturers.manage', 'label_ar': 'إدارة المصانع والعلامات التجارية', 'module': 'سلسلة التوريد'},
    {'permission_key': 'supply_chain.runs.manage', 'label_ar': 'إدارة تشغيلات التصنيع', 'module': 'سلسلة التوريد'},
    {'permission_key': 'supply_chain.sources.manage', 'label_ar': 'إدارة مصادر التوريد وشروط الموردين', 'module': 'سلسلة التوريد'},
    {'permission_key': 'supply_chain.plans.manage', 'label_ar': 'إعداد ومراجعة خطط التوريد', 'module': 'سلسلة التوريد'},
    {'permission_key': 'supply_chain.plans.approve', 'label_ar': 'اعتماد خطط التوريد', 'module': 'سلسلة التوريد'},
  ];
  for (final permission in permissions) {
    await db.insert('permissions', permission,
      conflictAlgorithm: ConflictAlgorithm.ignore);
  }
}
