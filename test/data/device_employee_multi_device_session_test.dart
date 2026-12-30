import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:naeemsoft_wms/data/device_sync_schema.dart';

void main() {
  setUpAll(sqfliteFfiInit);

  test('the same employee can have independent sessions on two approved devices', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);

    await db.execute('CREATE TABLE permissions (permission_key TEXT PRIMARY KEY, label_ar TEXT, module TEXT)');
    await db.execute('CREATE TABLE users (id INTEGER PRIMARY KEY, username TEXT NOT NULL)');
    await db.insert('users', {'id': 7, 'username': 'warehouse-admin'});

    await createDeviceSyncSchema(db);

    for (final deviceId in ['device-host-replacement', 'device-second-terminal']) {
      await db.insert('sync_devices', {
        'device_id': deviceId,
        'device_label': deviceId,
        'device_role': 'cashier',
        'token_hash': 'hash-$deviceId',
        'status': 'approved',
        'created_at': '2026-12-30T00:00:00.000Z',
      });
      await db.insert('sync_employee_sessions', {
        'token_hash': 'session-hash-$deviceId',
        'device_id': deviceId,
        'user_id': 7,
        'password_hash_snapshot': 'password-snapshot',
        'created_at': '2026-12-30T00:00:00.000Z',
        'expires_at': '2026-12-30T12:00:00.000Z',
      });
    }

    final sessions = await db.query(
      'sync_employee_sessions',
      columns: ['device_id', 'user_id'],
      where: 'user_id = ?',
      whereArgs: [7],
      orderBy: 'device_id',
    );

    expect(sessions, hasLength(2));
    expect(sessions.map((row) => row['user_id']).toSet(), {7});
    expect(
      sessions.map((row) => row['device_id']).toSet(),
      {'device-host-replacement', 'device-second-terminal'},
    );
  });
}
