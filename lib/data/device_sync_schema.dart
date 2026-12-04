import 'package:sqflite/sqflite.dart';

/// Approved phones that may connect to the organization's local WMS host.
Future<void> createDeviceSyncSchema(DatabaseExecutor db) async {
  await db.insert('permissions', {
    'permission_key': 'devices.manage',
    'label_ar': 'إدارة ربط الأجهزة والمزامنة',
    'module': 'الأجهزة والمزامنة',
  }, conflictAlgorithm: ConflictAlgorithm.ignore);
  await db.execute('''CREATE TABLE IF NOT EXISTS sync_devices (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    device_id TEXT NOT NULL UNIQUE,
    device_label TEXT NOT NULL,
    device_role TEXT NOT NULL CHECK(device_role IN ('cashier','inventory')),
    token_hash TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'pending' CHECK(status IN ('pending','approved','revoked')),
    created_at TEXT NOT NULL,
    approved_at TEXT,
    approved_by INTEGER,
    last_seen_at TEXT
  )''');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_sync_devices_status ON sync_devices(status, created_at)');
}
