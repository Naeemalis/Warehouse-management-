import 'package:sqflite/sqflite.dart';

import 'device_identity.dart';
import 'sync_entity_identity_store.dart';
import 'sync_transaction_envelope.dart';
import 'wms_database.dart';

/// Offline-first capture for manual cashbox operations and the opening balance.
/// The business row/setting and its outbox envelope are committed atomically.
extension WmsCashboxSyncOperations on WmsDatabase {
  Future<int> recordManualCashboxMovement({
    required bool incoming,
    required int amountMinor,
    required String description,
  }) async {
    if (amountMinor <= 0 || description.trim().isEmpty) {
      throw ArgumentError('A positive amount and description are required');
    }
    final originDeviceId = (await DeviceIdentity.loadOrCreate()).deviceId;
    final db = await database;
    return db.transaction((txn) async {
      final sessions = await txn.query('user_sessions',
        where: 'id=1', limit: 1);
      if (sessions.isEmpty) throw StateError('No active employee session');
      final userId = sessions.single['user_id'] as int;
      final users = await txn.query('users',
        columns: ['username'], where: 'id=? AND is_active=1',
        whereArgs: [userId], limit: 1);
      if (users.isEmpty) throw StateError('The active employee is unavailable');
      final username = users.single['username']?.toString() ?? '';
      if (username.isEmpty) throw StateError('The active employee has no username');
      final now = DateTime.now().toIso8601String();
      final transactionType = incoming ? 'other' : 'operating_expense';
      final id = await txn.insert('cashbox_transactions', {
        'transaction_type': transactionType,
        'amount_minor': amountMinor,
        'direction': incoming ? 'IN' : 'OUT',
        'description': description.trim(),
        'created_by': userId,
        'created_at': now,
      });
      final movementUid = await const SyncEntityIdentityStore().ensureLocalIdentity(
        transaction: txn, entityType: 'cashbox_transaction',
        originDeviceId: originDeviceId, localId: id.toString(),
        createdAt: DateTime.parse(now),
      );
      await const SyncTransactionOutbox().enqueue(
        transaction: txn, originDeviceId: originDeviceId,
        transactionType: 'cashbox.movement_recorded', schemaVersion: 1,
        actorId: username,
        payload: <String, Object?>{
          'movement_uid': movementUid,
          'transaction_type': transactionType,
          'amount_minor': amountMinor,
          'direction': incoming ? 'IN' : 'OUT',
          'description': description.trim(),
          'created_by_username': username,
          'created_at': now,
        },
      );
      return id;
    });
  }

  Future<void> saveCashboxOpeningBalance({required int amountMinor}) async {
    if (amountMinor < 0) throw ArgumentError('Opening balance cannot be negative');
    final originDeviceId = (await DeviceIdentity.loadOrCreate()).deviceId;
    final db = await database;
    await db.transaction((txn) async {
      final sessions = await txn.query('user_sessions',
        where: 'id=1', limit: 1);
      if (sessions.isEmpty) throw StateError('No active employee session');
      final userId = sessions.single['user_id'] as int;
      final users = await txn.query('users',
        columns: ['username'], where: 'id=? AND is_active=1',
        whereArgs: [userId], limit: 1);
      if (users.isEmpty) throw StateError('The active employee is unavailable');
      final username = users.single['username']?.toString() ?? '';
      if (username.isEmpty) throw StateError('The active employee has no username');
      final now = DateTime.now().toIso8601String();
      await txn.insert('app_settings', {
        'setting_key': 'cashbox_opening_balance_minor',
        'setting_value': amountMinor.toString(),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await const SyncTransactionOutbox().enqueue(
        transaction: txn, originDeviceId: originDeviceId,
        transactionType: 'cashbox.opening_balance_set', schemaVersion: 1,
        actorId: username,
        payload: <String, Object?>{
          'amount_minor': amountMinor,
          'changed_by_username': username,
          'changed_at': now,
        },
      );
    });
  }
}
