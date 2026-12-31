import 'dart:math';

import 'package:sqflite/sqflite.dart';

/// Maps a device-local SQLite primary key to a stable cross-device identity.
///
/// All methods that mutate this table must receive the caller's existing
/// business transaction. This keeps identity creation atomic with the row
/// that owns it. Integer IDs are never treated as portable identifiers.
class SyncEntityIdentityStore {
  const SyncEntityIdentityStore();

  static final RegExp _entityTypePattern =
      RegExp(r'^[a-z][a-z0-9_.-]{1,63}$');
  static final RegExp _uidPattern = RegExp(r'^[a-f0-9]{32}$');

  Future<String> ensureLocalIdentity({
    required DatabaseExecutor transaction,
    required String entityType,
    required String originDeviceId,
    required String localId,
    String? syncUid,
    DateTime? createdAt,
  }) async {
    _validateEntityType(entityType);
    _validateIdentityPart(originDeviceId, 'originDeviceId');
    _validateIdentityPart(localId, 'localId');
    if (syncUid != null && !_uidPattern.hasMatch(syncUid)) {
      throw ArgumentError.value(syncUid, 'syncUid', 'Expected 32 lowercase hex characters');
    }

    final existing = await transaction.query(
      'sync_entity_identity',
      columns: ['sync_uid'],
      where: 'entity_type=? AND origin_device_id=? AND local_id=?',
      whereArgs: [entityType, originDeviceId, localId],
      limit: 1,
    );
    if (existing.isNotEmpty) {
      final storedUid = existing.single['sync_uid'] as String;
      if (syncUid != null && syncUid != storedUid) {
        throw StateError('Local entity already has a different synchronization identity');
      }
      return storedUid;
    }

    final uid = syncUid ?? _newUid();
    await transaction.insert('sync_entity_identity', {
      'entity_type': entityType,
      'origin_device_id': originDeviceId,
      'local_id': localId,
      'sync_uid': uid,
      'created_at': (createdAt ?? DateTime.now()).toUtc().toIso8601String(),
    });
    return uid;
  }

  Future<String?> findLocalId({
    required DatabaseExecutor database,
    required String entityType,
    required String syncUid,
  }) async {
    _validateEntityType(entityType);
    if (!_uidPattern.hasMatch(syncUid)) {
      throw ArgumentError.value(syncUid, 'syncUid');
    }
    final rows = await database.query(
      'sync_entity_identity',
      columns: ['local_id'],
      where: 'entity_type=? AND sync_uid=?',
      whereArgs: [entityType, syncUid],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.single['local_id'] as String;
  }

  /// Resolves the UID already attached to a local row, regardless of the
  /// device that originally created it. More than one match means the local
  /// integer row has been ambiguously mapped and must not be exported.
  Future<String?> findUniqueLocalIdentity({
    required DatabaseExecutor database,
    required String entityType,
    required String localId,
  }) async {
    _validateEntityType(entityType);
    _validateIdentityPart(localId, 'localId');
    final rows = await database.query(
      'sync_entity_identity',
      columns: ['sync_uid'],
      where: 'entity_type=? AND local_id=?',
      whereArgs: [entityType, localId],
      limit: 2,
    );
    if (rows.length > 1) {
      throw StateError('Local entity has multiple synchronization identities');
    }
    return rows.isEmpty ? null : rows.single['sync_uid'] as String;
  }

  Future<String?> findSyncUid({
    required DatabaseExecutor database,
    required String entityType,
    required String originDeviceId,
    required String localId,
  }) async {
    _validateEntityType(entityType);
    _validateIdentityPart(originDeviceId, 'originDeviceId');
    _validateIdentityPart(localId, 'localId');
    final rows = await database.query(
      'sync_entity_identity',
      columns: ['sync_uid'],
      where: 'entity_type=? AND origin_device_id=? AND local_id=?',
      whereArgs: [entityType, originDeviceId, localId],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.single['sync_uid'] as String;
  }

  /// Binds a host-issued canonical ID without silently rebinding an identity.
  Future<void> bindCentralId({
    required DatabaseExecutor transaction,
    required String entityType,
    required String syncUid,
    required String centralId,
  }) async {
    _validateEntityType(entityType);
    if (!_uidPattern.hasMatch(syncUid)) {
      throw ArgumentError.value(syncUid, 'syncUid');
    }
    _validateIdentityPart(centralId, 'centralId');

    final identity = await transaction.query(
      'sync_entity_identity',
      columns: ['central_id'],
      where: 'entity_type=? AND sync_uid=?',
      whereArgs: [entityType, syncUid],
      limit: 1,
    );
    if (identity.isEmpty) {
      throw StateError('Cannot bind a central ID to an unknown local entity identity');
    }
    final current = identity.single['central_id'] as String?;
    if (current != null && current != centralId) {
      throw StateError('Synchronization identity is already bound to another central ID');
    }

    final collision = await transaction.query(
      'sync_entity_identity',
      columns: ['sync_uid'],
      where: 'entity_type=? AND central_id=? AND sync_uid<>?',
      whereArgs: [entityType, centralId, syncUid],
      limit: 1,
    );
    if (collision.isNotEmpty) {
      throw StateError('Central ID is already assigned to another synchronization identity');
    }

    await transaction.update(
      'sync_entity_identity',
      {'central_id': centralId},
      where: 'entity_type=? AND sync_uid=?',
      whereArgs: [entityType, syncUid],
    );
  }

  Future<String?> findSyncUidByCentralId({
    required DatabaseExecutor database,
    required String entityType,
    required String centralId,
  }) async {
    _validateEntityType(entityType);
    _validateIdentityPart(centralId, 'centralId');
    final rows = await database.query(
      'sync_entity_identity',
      columns: ['sync_uid'],
      where: 'entity_type=? AND central_id=?',
      whereArgs: [entityType, centralId],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.single['sync_uid'] as String;
  }

  static void _validateEntityType(String value) {
    if (!_entityTypePattern.hasMatch(value)) {
      throw ArgumentError.value(value, 'entityType');
    }
  }

  static void _validateIdentityPart(String value, String name) {
    if (value.trim().isEmpty || value.length > 160) {
      throw ArgumentError.value(value, name);
    }
  }

  static String _newUid() {
    final random = Random.secure();
    return List<int>.generate(16, (_) => random.nextInt(256))
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
  }
}
