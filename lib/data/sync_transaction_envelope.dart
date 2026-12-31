import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

/// A stable, versioned business operation exchanged between local WMS replicas.
///
/// The payload must describe one complete business operation, not an arbitrary
/// collection of SQLite rows. Foreign-key IDs in the payload must be expressed
/// as stable sync identities by the operation-specific codec.
class SyncTransactionEnvelope {
  const SyncTransactionEnvelope({
    required this.transactionUid,
    required this.originDeviceId,
    required this.localSequence,
    required this.transactionType,
    required this.schemaVersion,
    required this.createdAt,
    required this.payload,
    this.actorId,
  });

  final String transactionUid;
  final String originDeviceId;
  final int localSequence;
  final String transactionType;
  final int schemaVersion;
  final String? actorId;
  final DateTime createdAt;
  final Map<String, Object?> payload;

  Map<String, Object?> toJson() => {
        'transaction_uid': transactionUid,
        'origin_device_id': originDeviceId,
        'local_sequence': localSequence,
        'transaction_type': transactionType,
        'schema_version': schemaVersion,
        'actor_id': actorId,
        'created_at': createdAt.toUtc().toIso8601String(),
        'payload': payload,
      };

  String encode() => jsonEncode(toJson());

  factory SyncTransactionEnvelope.decode(String source) {
    final decoded = jsonDecode(source);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Transaction envelope must be a JSON object');
    }
    final payload = decoded['payload'];
    final createdAt = DateTime.tryParse(decoded['created_at']?.toString() ?? '');
    final envelope = SyncTransactionEnvelope(
      transactionUid: decoded['transaction_uid']?.toString() ?? '',
      originDeviceId: decoded['origin_device_id']?.toString() ?? '',
      localSequence: decoded['local_sequence'] is int
          ? decoded['local_sequence'] as int
          : -1,
      transactionType: decoded['transaction_type']?.toString() ?? '',
      schemaVersion: decoded['schema_version'] is int
          ? decoded['schema_version'] as int
          : -1,
      actorId: decoded['actor_id']?.toString(),
      createdAt: createdAt ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      payload: payload is Map
          ? payload.map((key, value) => MapEntry(key.toString(), value))
          : const <String, Object?>{},
    );
    envelope.validate();
    return envelope;
  }

  void validate() {
    if (!_isUid(transactionUid) || !_isUid(originDeviceId)) {
      throw const FormatException('Invalid transaction or origin device identity');
    }
    if (localSequence < 1 || schemaVersion < 1) {
      throw const FormatException('Invalid transaction sequence or schema version');
    }
    if (!RegExp(r'^[a-z][a-z0-9_.-]{1,63}$').hasMatch(transactionType)) {
      throw const FormatException('Invalid transaction type');
    }
    if (createdAt.millisecondsSinceEpoch <= 0) {
      throw const FormatException('Invalid transaction timestamp');
    }
    // Fail early if a caller places a non-JSON value in the payload.
    jsonEncode(payload);
  }

  static bool _isUid(String value) =>
      value.length >= 16 &&
      value.length <= 128 &&
      RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(value);
}

/// Durable local outbox. Call enqueue from the SAME SQLite transaction that
/// commits the business operation so a crash cannot save one without the other.
class SyncTransactionOutbox {
  const SyncTransactionOutbox();

  Future<SyncTransactionEnvelope> enqueue({
    required DatabaseExecutor transaction,
    required String originDeviceId,
    required String transactionType,
    required int schemaVersion,
    required Map<String, Object?> payload,
    String? actorId,
    DateTime? createdAt,
  }) async {
    if (!SyncTransactionEnvelope._isUid(originDeviceId)) {
      throw ArgumentError.value(originDeviceId, 'originDeviceId');
    }
    final rows = await transaction.rawQuery(
      'SELECT COALESCE(MAX(local_sequence),0)+1 AS next_sequence '
      'FROM sync_transaction_outbox WHERE origin_device_id=?',
      [originDeviceId],
    );
    final sequence = (rows.first['next_sequence'] as num).toInt();
    final envelope = SyncTransactionEnvelope(
      transactionUid: _newUid(),
      originDeviceId: originDeviceId,
      localSequence: sequence,
      transactionType: transactionType,
      schemaVersion: schemaVersion,
      actorId: actorId,
      createdAt: (createdAt ?? DateTime.now()).toUtc(),
      payload: payload,
    );
    envelope.validate();
    await transaction.insert('sync_transaction_outbox', {
      'transaction_uid': envelope.transactionUid,
      'origin_device_id': envelope.originDeviceId,
      'local_sequence': envelope.localSequence,
      'transaction_type': envelope.transactionType,
      'schema_version': envelope.schemaVersion,
      'actor_id': envelope.actorId,
      'created_at': envelope.createdAt.toIso8601String(),
      'payload_json': jsonEncode(envelope.payload),
      'status': 'pending',
      'attempts': 0,
    });
    return envelope;
  }

  Future<List<SyncTransactionEnvelope>> pending({
    required DatabaseExecutor database,
    required String originDeviceId,
    int limit = 100,
  }) async {
    if (limit < 1 || limit > 500) {
      throw ArgumentError.value(limit, 'limit', 'Must be between 1 and 500');
    }
    final rows = await database.query(
      'sync_transaction_outbox',
      where: 'origin_device_id=? AND status IN (?,?)',
      whereArgs: [originDeviceId, 'pending', 'in_flight'],
      orderBy: 'local_sequence ASC',
      limit: limit,
    );
    return rows.map((row) => SyncTransactionEnvelope(
      transactionUid: row['transaction_uid'] as String,
      originDeviceId: row['origin_device_id'] as String,
      localSequence: row['local_sequence'] as int,
      transactionType: row['transaction_type'] as String,
      schemaVersion: row['schema_version'] as int,
      actorId: row['actor_id']?.toString(),
      createdAt: DateTime.parse(row['created_at'] as String).toUtc(),
      payload: (jsonDecode(row['payload_json'] as String) as Map)
          .map((key, value) => MapEntry(key.toString(), value)),
    )).toList(growable: false);
  }

  Future<void> markAccepted({
    required DatabaseExecutor transaction,
    required String transactionUid,
    required int centralSequence,
  }) async {
    if (centralSequence < 1) {
      throw ArgumentError.value(centralSequence, 'centralSequence');
    }
    final changed = await transaction.update(
      'sync_transaction_outbox',
      {'status': 'accepted', 'central_sequence': centralSequence},
      where: 'transaction_uid=? AND status IN (?,?)',
      whereArgs: [transactionUid, 'pending', 'in_flight'],
    );
    if (changed != 1) {
      throw StateError('Outbox transaction was not pending or was already acknowledged');
    }
  }

  String _newUid() {
    final random = Random.secure();
    return List<int>.generate(16, (_) => random.nextInt(256))
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
  }
}
