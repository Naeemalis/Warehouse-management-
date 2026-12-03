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
    UNIQUE(session_id,product_id)
  )''');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_stocktake_lines_session ON stocktake_lines(session_id,product_id)');
}
