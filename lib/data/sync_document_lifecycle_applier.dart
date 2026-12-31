import 'package:sqflite/sqflite.dart';

import 'sync_entity_identity_store.dart';
import 'sync_transaction_envelope.dart';

class SyncDocumentLifecycleApplier {
  const SyncDocumentLifecycleApplier();

  Future<Map<String, Object?>> apply({
    required DatabaseExecutor transaction,
    required SyncTransactionEnvelope envelope,
  }) async {
    final uid = envelope.payload['document_uid']?.toString() ?? '';
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(uid)) {
      throw const FormatException('Invalid document lifecycle UID');
    }
    const identities = SyncEntityIdentityStore();
    final localId = await identities.findLocalId(
      database: transaction, entityType: 'document', syncUid: uid,
    );
    if (localId == null) {
      return {'applied': false, 'reason': 'Document draft has not arrived'};
    }
    final documentId = int.tryParse(localId);
    if (documentId == null) throw StateError('Invalid local document ID');
    final rows = await transaction.query(
      'documents', where: 'id=?', whereArgs: [documentId], limit: 1,
    );
    if (rows.isEmpty) throw StateError('Document row is missing');
    final document = rows.single;
    final payload = envelope.payload;
    final type = envelope.transactionType;
    if (type == 'document.submitted') {
      if (document['status'] != 'draft' || payload['status'] != 'pending_approval') {
        throw StateError('Invalid document submission transition');
      }
      final submittedAt = payload['submitted_at']?.toString() ?? '';
      if (submittedAt.isEmpty) throw const FormatException('Missing submitted_at');
      await transaction.update('documents', {
        'status': 'pending_approval', 'submitted_at': submittedAt,
      }, where: 'id=?', whereArgs: [documentId]);
      await _applyHistory(transaction, envelope, documentId);
    } else if (type == 'document.rejected') {
      if (document['status'] != 'pending_approval' || payload['status'] != 'rejected') {
        throw StateError('Invalid document rejection transition');
      }
      final reason = payload['rejection_reason']?.toString().trim() ?? '';
      if (reason.isEmpty) throw const FormatException('Missing rejection reason');
      await transaction.update('documents', {
        'status': 'rejected', 'rejection_reason': reason,
      }, where: 'id=?', whereArgs: [documentId]);
      await _applyHistory(transaction, envelope, documentId);
    } else if (type == 'document.delivered') {
      if (document['status'] != 'approved' ||
          document['delivery_status'] == 'delivered' ||
          payload['delivery_status'] != 'delivered') {
        throw StateError('Only an approved undelivered document can be delivered');
      }
      final username = payload['delivered_by_username']?.toString() ?? '';
      final actors = await transaction.query(
        'users', columns: ['id'], where: 'username=? AND is_active=1',
        whereArgs: [username], limit: 1,
      );
      final deliveredAt = payload['delivered_at']?.toString() ?? '';
      if (actors.isEmpty || deliveredAt.isEmpty) {
        return {'applied': false, 'reason': 'Delivery actor or timestamp is unavailable'};
      }
      await transaction.update('documents', {
        'delivery_status': 'delivered', 'delivered_by': actors.single['id'],
        'delivered_at': deliveredAt,
        'recipient_name': payload['recipient_name']?.toString(),
        'recipient_signature_note': payload['recipient_signature_note']?.toString(),
      }, where: 'id=?', whereArgs: [documentId]);
    } else {
      return {'applied': false, 'reason': 'Unsupported document lifecycle event'};
    }
    return {'applied': true, 'document_id': documentId, 'document_uid': uid};
  }

  Future<void> _applyHistory(
    DatabaseExecutor transaction,
    SyncTransactionEnvelope envelope,
    int documentId,
  ) async {
    final rawHistory = envelope.payload['approval_history'];
    if (rawHistory is! List) throw const FormatException('Invalid approval history');
    const identities = SyncEntityIdentityStore();
    for (final raw in rawHistory) {
      if (raw is! Map) throw const FormatException('Invalid approval history entry');
      final item = Map<String, Object?>.from(raw);
      final uid = item['history_uid']?.toString() ?? '';
      final action = item['action']?.toString() ?? '';
      if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(uid) ||
          !{'submitted', 'approved', 'rejected', 'cancelled'}.contains(action)) {
        throw const FormatException('Invalid approval history identity or action');
      }
      if (await identities.findLocalId(
        database: transaction, entityType: 'approval_history', syncUid: uid,
      ) != null) continue;
      final username = item['actor_username']?.toString() ?? '';
      final actors = await transaction.query(
        'users', columns: ['id'], where: 'username=?',
        whereArgs: [username], limit: 1,
      );
      if (actors.isEmpty) throw StateError('Approval history actor is unavailable');
      final historyId = await transaction.insert('approval_history', {
        'document_id': documentId, 'action': action,
        'actor_id': actors.single['id'],
        'actor_name_snapshot': item['actor_name_snapshot']?.toString(),
        'notes': item['notes']?.toString(),
        'created_at': item['created_at']?.toString() ??
            envelope.createdAt.toUtc().toIso8601String(),
      });
      await identities.ensureLocalIdentity(
        transaction: transaction, entityType: 'approval_history',
        originDeviceId: envelope.originDeviceId, localId: historyId.toString(),
        syncUid: uid, createdAt: envelope.createdAt,
      );
    }
  }
}
