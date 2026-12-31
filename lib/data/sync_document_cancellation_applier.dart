import 'package:sqflite/sqflite.dart';

import 'sync_entity_identity_store.dart';
import 'sync_transaction_envelope.dart';

class SyncDocumentCancellationApplier {
  const SyncDocumentCancellationApplier();

  Future<Map<String, Object?>> apply({
    required DatabaseExecutor transaction,
    required SyncTransactionEnvelope envelope,
  }) async {
    final payload = envelope.payload;
    final uid = payload['document_uid']?.toString() ?? '';
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(uid) || payload['status'] != 'cancelled') {
      throw const FormatException('Invalid document cancellation snapshot');
    }
    const ids = SyncEntityIdentityStore();
    final localId = await ids.findLocalId(database: transaction, entityType: 'document', syncUid: uid);
    if (localId == null) return {'applied': false, 'reason': 'Original document is not available'};
    final documentId = int.tryParse(localId);
    if (documentId == null) throw StateError('Invalid original document identity');
    final docs = await transaction.query('documents', where: 'id=?', whereArgs: [documentId], limit: 1);
    if (docs.isEmpty || docs.single['status'] != 'approved') {
      throw StateError('Only an approved original document can be cancelled');
    }
    final reversals = await transaction.query('documents',
      columns: ['id'],
      where: "reference_document_id=? AND kind='adjustment' AND status='approved'",
      whereArgs: [documentId], limit: 1);
    if (reversals.isEmpty) {
      return {'applied': false, 'reason': 'Approved stock reversal has not arrived'};
    }
    final reason = payload['rejection_reason']?.toString().trim() ?? '';
    if (reason.isEmpty) throw const FormatException('Cancellation reason is missing');
    await transaction.update('documents', {
      'status': 'cancelled', 'rejection_reason': reason,
    }, where: 'id=?', whereArgs: [documentId]);
    final history = payload['approval_history'];
    if (history is! List) throw const FormatException('Invalid cancellation history');
    for (final raw in history) {
      if (raw is! Map) throw const FormatException('Invalid cancellation history row');
      final item = Map<String, Object?>.from(raw);
      final historyUid = item['history_uid']?.toString() ?? '';
      if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(historyUid)) throw const FormatException('Invalid history identity');
      if (await ids.findLocalId(database: transaction, entityType: 'approval_history', syncUid: historyUid) != null) continue;
      final username = item['actor_username']?.toString() ?? '';
      final actors = await transaction.query('users', columns: ['id'],
        where: 'username=?', whereArgs: [username], limit: 1);
      if (actors.isEmpty) throw StateError('Cancellation actor is unavailable');
      final historyId = await transaction.insert('approval_history', {
        'document_id': documentId, 'action': item['action'],
        'actor_id': actors.single['id'],
        'actor_name_snapshot': item['actor_name_snapshot'],
        'notes': item['notes'],
        'created_at': item['created_at']?.toString() ?? envelope.createdAt.toUtc().toIso8601String(),
      });
      await ids.ensureLocalIdentity(transaction: transaction, entityType: 'approval_history',
        originDeviceId: envelope.originDeviceId, localId: historyId.toString(),
        syncUid: historyUid, createdAt: envelope.createdAt);
    }
    return {'applied': true, 'document_id': documentId, 'document_uid': uid,
      'reversal_document_id': reversals.single['id'], 'status': 'cancelled'};
  }
}
