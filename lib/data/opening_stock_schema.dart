import 'package:sqflite/sqflite.dart';

/// One-time, costed opening inventory. Approval posts a normal stock receipt
/// with document_type='opening_stock', so FIFO and batch expiry remain unified.
Future<void> createOpeningStockSchema(DatabaseExecutor db) async {
  await db.execute('''CREATE TABLE IF NOT EXISTS opening_stock_sessions (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    session_no TEXT NOT NULL UNIQUE,
    effective_date TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'draft' CHECK(status IN ('draft','approved','cancelled')),
    notes TEXT,
    document_id INTEGER REFERENCES documents(id) ON DELETE RESTRICT,
    created_by INTEGER,
    created_at TEXT NOT NULL,
    approved_by INTEGER,
    approved_at TEXT
  )''');
  await db.execute('''CREATE TABLE IF NOT EXISTS opening_stock_lines (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    session_id INTEGER NOT NULL REFERENCES opening_stock_sessions(id) ON DELETE CASCADE,
    product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
    product_name_snapshot TEXT NOT NULL,
    unit_name_snapshot TEXT NOT NULL,
    entered_quantity REAL NOT NULL CHECK(entered_quantity > 0),
    factor_to_base_snapshot REAL NOT NULL CHECK(factor_to_base_snapshot > 0),
    base_quantity REAL NOT NULL CHECK(base_quantity > 0),
    unit_cost_minor INTEGER NOT NULL CHECK(unit_cost_minor >= 0),
    expiry_date TEXT,
    created_at TEXT NOT NULL
  )''');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_opening_stock_lines_session ON opening_stock_lines(session_id,product_id)');
}
