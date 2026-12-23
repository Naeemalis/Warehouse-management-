import 'package:sqflite/sqflite.dart';

Future<void> createStocktakeSchema(DatabaseExecutor db) async {
  await db.execute('''CREATE TABLE IF NOT EXISTS stocktake_sessions (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    session_no TEXT NOT NULL UNIQUE,
    status TEXT NOT NULL DEFAULT 'draft' CHECK(status IN ('draft','approved','cancelled')),
    started_at TEXT NOT NULL,
    completed_at TEXT,
    adjustment_document_id INTEGER REFERENCES documents(id) ON DELETE RESTRICT,
    notes TEXT,
    created_by INTEGER,
    approved_by INTEGER,
    approved_at TEXT
  )''');
  await db.execute('''CREATE TABLE IF NOT EXISTS stocktake_lines (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    session_id INTEGER NOT NULL REFERENCES stocktake_sessions(id) ON DELETE CASCADE,
    product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
    expected_quantity_base REAL NOT NULL,
    counted_quantity_base REAL,
    variance_quantity_base REAL,
    notes TEXT,
    counted_by INTEGER,
    counted_at TEXT,
    counted_movement_id_snapshot INTEGER,
    UNIQUE(session_id,product_id)
  )''');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_stocktake_lines_session ON stocktake_lines(session_id,product_id)');

  await db.execute('''CREATE TABLE IF NOT EXISTS stocktake_adjustment_reviews (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    session_id INTEGER NOT NULL UNIQUE REFERENCES stocktake_sessions(id) ON DELETE RESTRICT,
    status TEXT NOT NULL DEFAULT 'reviewed' CHECK(status IN ('reviewed','approved','superseded')),
    shortage_cost_minor INTEGER NOT NULL DEFAULT 0 CHECK(shortage_cost_minor >= 0),
    surplus_cost_minor INTEGER NOT NULL DEFAULT 0 CHECK(surplus_cost_minor >= 0),
    created_by INTEGER,
    created_at TEXT NOT NULL,
    approved_by INTEGER,
    approved_at TEXT
  )''');
  await db.execute('''CREATE TABLE IF NOT EXISTS stocktake_adjustment_review_lines (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    review_id INTEGER NOT NULL REFERENCES stocktake_adjustment_reviews(id) ON DELETE RESTRICT,
    stocktake_line_id INTEGER NOT NULL REFERENCES stocktake_lines(id) ON DELETE RESTRICT,
    variance_quantity_base REAL NOT NULL,
    cost_minor INTEGER NOT NULL DEFAULT 0 CHECK(cost_minor >= 0),
    valuation_method TEXT NOT NULL,
    UNIQUE(review_id,stocktake_line_id)
  )''');
  // Preserve the exact source batch and source-unit cost for every reviewed
  // variance allocation. REAL extended cost retains fractional minor units
  // until the review total is rounded once for the accounting journal.
  await db.execute('''CREATE TABLE IF NOT EXISTS stocktake_adjustment_review_allocations (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    review_line_id INTEGER NOT NULL REFERENCES stocktake_adjustment_review_lines(id) ON DELETE RESTRICT,
    batch_id INTEGER REFERENCES stock_batches(id) ON DELETE RESTRICT,
    source_document_line_id INTEGER NOT NULL REFERENCES document_lines(id) ON DELETE RESTRICT,
    quantity_base REAL NOT NULL CHECK(quantity_base > 0),
    entered_quantity REAL NOT NULL CHECK(entered_quantity > 0),
    unit_name_snapshot TEXT NOT NULL,
    factor_to_base_snapshot REAL NOT NULL CHECK(factor_to_base_snapshot > 0),
    unit_price_minor INTEGER NOT NULL CHECK(unit_price_minor > 0),
    extended_cost_minor REAL NOT NULL CHECK(extended_cost_minor > 0)
  )''');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_stocktake_review_allocations_line ON stocktake_adjustment_review_allocations(review_line_id)');
}
