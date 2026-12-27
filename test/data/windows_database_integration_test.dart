import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:naeemsoft_wms/data/wms_database.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    // GitHub's Windows compatibility workflow executes this integration test
    // on a non-Windows runner; install the FFI factory explicitly there.
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await WmsDatabase.initializePlatformDatabase();
  });

  test('Windows SQLite creates schema and persists CRUD and transaction writes', () async {
    final database = await WmsDatabase.instance.database;

    final integrity = await database.rawQuery('PRAGMA quick_check');
    expect(integrity, isNotEmpty);
    expect(integrity.first.values.first, 'ok');

    const key = 'windows_runtime_integration_test';
    await database.insert('app_settings', {
      'setting_key': key,
      'setting_value': 'created',
    }, conflictAlgorithm: ConflictAlgorithm.replace);

    var rows = await database.query(
      'app_settings',
      columns: ['setting_value'],
      where: 'setting_key=?',
      whereArgs: [key],
      limit: 1,
    );
    expect(rows.single['setting_value'], 'created');

    await database.transaction((txn) async {
      await txn.update(
        'app_settings',
        {'setting_value': 'transaction-updated'},
        where: 'setting_key=?',
        whereArgs: [key],
      );
    });

    rows = await database.query(
      'app_settings',
      columns: ['setting_value'],
      where: 'setting_key=?',
      whereArgs: [key],
      limit: 1,
    );
    expect(rows.single['setting_value'], 'transaction-updated');

    await database.delete(
      'app_settings',
      where: 'setting_key=?',
      whereArgs: [key],
    );
    rows = await database.query(
      'app_settings',
      where: 'setting_key=?',
      whereArgs: [key],
    );
    expect(rows, isEmpty);
  });
}
