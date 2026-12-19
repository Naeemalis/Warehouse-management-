import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart';

import 'wms_database.dart';

/// Executes one authenticated remote command on the authoritative SQLite DB.
///
/// The caller must supply a permission key and a business mutation callback.
/// The callback receives the same SQLite transaction used for authorization
/// and the idempotency receipt, so document rows, stock movements, and the
/// receipt can commit or roll back together.
class TransactionCommandExecutor {
  TransactionCommandExecutor._();

  static final TransactionCommandExecutor instance =
      TransactionCommandExecutor._();

  String _sha256(String value) =>
      sha256.convert(utf8.encode(value)).toString();

  Future<Map<String, Object?>> execute({
    required String deviceId,
    required String sessionToken,
    required String requestUid,
    required String commandType,
    required String permissionKey,
    required Map<String, Object?> payload,
    required Future<Map<String, Object?>> Function(
      Transaction transaction,
      int actorId,
    ) apply,
  }) async {
    if (!RegExp(r'^[A-Za-z0-9_-]{16,96}$').hasMatch(deviceId) ||
        !RegExp(r'^[A-Za-z0-9_-]{16,96}$').hasMatch(requestUid) ||
        sessionToken.length < 32 ||
        commandType.trim().isEmpty ||
        permissionKey.trim().isEmpty) {
      throw ArgumentError('Invalid remote command identity or metadata');
    }

    final payloadJson = jsonEncode(payload);
    final payloadHash = _sha256(payloadJson);
    final tokenHash = _sha256(sessionToken);
    final db = await WmsDatabase.instance.database;

    return db.transaction((txn) async {
      final sessions = await txn.rawQuery('''
        SELECT s.user_id, s.expires_at, s.revoked_at,
               u.is_active, d.status AS device_status
        FROM sync_remote_sessions s
        JOIN users u ON u.id=s.user_id
        JOIN sync_devices d ON d.device_id=s.device_id
        WHERE s.token_hash=? AND s.device_id=?
        LIMIT 1
      ''', [tokenHash, deviceId]);

      if (sessions.isEmpty) {
        throw StateError('Remote employee session is not valid');
      }
      final session = sessions.first;
      final expiresAt = DateTime.tryParse(session['expires_at'] as String? ?? '');
      if (session['revoked_at'] != null ||
          session['is_active'] != 1 ||
          session['device_status'] != 'approved' ||
          expiresAt == null ||
          !expiresAt.isAfter(DateTime.now().toUtc())) {
        throw StateError('Remote employee session has expired or been revoked');
      }

      final actorId = session['user_id'] as int;

      final overrides = await txn.query(
        'user_permissions',
        columns: ['is_allowed'],
        where: 'user_id=? AND permission_key=?',
        whereArgs: [actorId, permissionKey],
        limit: 1,
      );

      var allowed = overrides.isNotEmpty && overrides.first['is_allowed'] == 1;
      if (overrides.isEmpty) {
        final roles = await txn.rawQuery('''
          SELECT rp.is_allowed
          FROM users u
          JOIN role_permissions rp ON rp.role_id=u.role_id
          WHERE u.id=? AND rp.permission_key=?
          LIMIT 1
        ''', [actorId, permissionKey]);
        allowed = roles.isNotEmpty && roles.first['is_allowed'] == 1;
      }
      if (!allowed) {
        throw StateError('Employee does not have permission: $permissionKey');
      }


      // A retry with the same request UID returns the original result. Reusing
      // that UID for different content is rejected rather than double-posted.
      final previous = await txn.query(
        'sync_command_receipts',
        where: 'device_id=? AND request_uid=?',
        whereArgs: [deviceId, requestUid],
        limit: 1,
      );
      if (previous.isNotEmpty) {
        final receipt = previous.first;
        if (receipt['payload_hash'] != payloadHash ||
            receipt['command_type'] != commandType ||
            receipt['actor_id'] != actorId) {
          throw StateError('Idempotency key was reused with different content');
        }
        final decoded = jsonDecode(receipt['response_json'] as String);
        if (decoded is! Map<String, dynamic>) {
          throw StateError('Stored command receipt is invalid');
        }
        return Map<String, Object?>.from(decoded);
      }

      final response = await apply(txn, actorId);
      final responseJson = jsonEncode(response);
      await txn.insert('sync_command_receipts', {
        'device_id': deviceId,
        'request_uid': requestUid,
        'actor_id': actorId,
        'command_type': commandType,
        'payload_hash': payloadHash,
        'response_json': responseJson,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      });

      return response;
    });
  }
}
