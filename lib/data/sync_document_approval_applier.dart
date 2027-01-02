import 'package:sqflite/sqflite.dart';

import 'sync_entity_identity_store.dart';
import 'sync_transaction_envelope.dart';

class SyncDocumentApprovalApplier {
  const SyncDocumentApprovalApplier();

  Future<Map<String, Object?>> apply({
    required DatabaseExecutor transaction,
    required SyncTransactionEnvelope envelope,
  }) async {
    final payload = envelope.payload;
    final uid = payload['document_uid']?.toString() ?? '';
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(uid) || payload['status'] != 'approved') {
      throw const FormatException('Invalid approved document snapshot');
    }
    const ids = SyncEntityIdentityStore();
    final localDocumentId = await ids.findLocalId(
      database: transaction, entityType: 'document', syncUid: uid,
    );
    if (localDocumentId == null) return {'applied': false, 'reason': 'Document draft is missing'};
    final documentId = int.tryParse(localDocumentId);
    if (documentId == null) throw StateError('Invalid document identity');
    final docs = await transaction.query('documents', where: 'id=?', whereArgs: [documentId], limit: 1);
    if (docs.isEmpty) throw StateError('Document row is missing');
    final doc = docs.single;
    if (doc['status'] != 'pending_approval') throw StateError('Only pending documents can be approved');
    final kind = doc['kind']?.toString() ?? '';
    if (!{'receipt', 'issue', 'return_in', 'return_out', 'adjustment'}.contains(kind)) {
      throw StateError('Unsupported stock document kind: ' + kind);
    }
    var adjustmentSourceKind = '';
    Map<String, Object?>? referencedSourceDocument;
    if (kind == 'adjustment' || kind == 'return_in' || kind == 'return_out') {
      final sourceId = doc['reference_document_id'] as int?;
      if (sourceId == null) throw StateError('Stock return/reversal has no original document');
      final sourceDocs = await transaction.query(
        'documents',
        columns: ['kind', 'status', 'stock_location_id'],
        where: 'id=?',
        whereArgs: [sourceId],
        limit: 1,
      );
      final expectedSourceKind = kind == 'return_in'
          ? 'issue'
          : kind == 'return_out'
              ? 'receipt'
              : null;
      if (sourceDocs.isEmpty || sourceDocs.single['status'] != 'approved' ||
          (expectedSourceKind != null && sourceDocs.single['kind'] != expectedSourceKind) ||
          (kind == 'adjustment' && !( {'receipt', 'issue'}.contains(sourceDocs.single['kind']) ))) {
        throw StateError('Stock return/reversal source is missing, unapproved, or has the wrong kind');
      }
      referencedSourceDocument = sourceDocs.single;
      if (kind == 'adjustment') adjustmentSourceKind = sourceDocs.single['kind'].toString();
    }
    final movementStockLocationId = kind == 'receipt'
        ? doc['stock_location_id']
        : (kind == 'adjustment' &&
                adjustmentSourceKind == 'receipt' &&
                referencedSourceDocument != null
            ? referencedSourceDocument['stock_location_id']
            : null);
    final approverName = payload['approved_by_username']?.toString() ?? '';
    final approvers = await transaction.query('users', columns: ['id'],
      where: 'username=? AND is_active=1', whereArgs: [approverName], limit: 1);
    if (approvers.isEmpty) return {'applied': false, 'reason': 'Approver is not available'};
    final approverId = approvers.single['id'] as int;
    final lines = await transaction.query('document_lines', where: 'document_id=?',
      whereArgs: [documentId], orderBy: 'id ASC');
    if (lines.isEmpty) throw StateError('Cannot approve an empty document');
    final rawMovements = payload['stock_movements'];
    if (rawMovements is! List || rawMovements.length != lines.length) {
      throw const FormatException('Stock movement count differs from document line count');
    }
    final lineByUid = <String, Map<String, Object?>>{};
    for (final line in lines) {
      final lineUid = await ids.findUniqueLocalIdentity(database: transaction,
        entityType: 'document_line', localId: line['id'].toString());
      if (lineUid == null) throw StateError('Document line has no stable identity');
      lineByUid[lineUid] = line;
    }
    final expectedDirection = kind == 'adjustment'
        ? (adjustmentSourceKind == 'issue' ? 'IN' : 'OUT')
        : ((kind == 'receipt' || kind == 'return_in') ? 'IN' : 'OUT');
    final seenLines = <String>{};
    for (final rawMovement in rawMovements) {
      if (rawMovement is! Map) throw const FormatException('Invalid stock movement');
      final movement = Map<String, Object?>.from(rawMovement);
      final movementUid = movement['movement_uid']?.toString() ?? '';
      final lineUid = movement['document_line_uid']?.toString() ?? '';
      final line = lineByUid[lineUid];
      if (line == null || !seenLines.add(lineUid) ||
          !RegExp(r'^[a-f0-9]{32}$').hasMatch(movementUid) ||
          movement['direction'] != expectedDirection) {
        throw const FormatException('Invalid or duplicate stock movement identity');
      }
      final productRows = await transaction.query(
        'products', columns: ['sync_uid'],
        where: 'id=?', whereArgs: [line['product_id']], limit: 1,
      );
      if (productRows.isEmpty ||
          productRows.single['sync_uid'] != movement['product_sync_uid']) {
        throw StateError('Stock movement product identity does not match its document line');
      }
      final quantity = _positive(movement['quantity_base'], 'movement quantity');
      final lineQuantity = (line['base_quantity'] as num).toDouble();
      if ((quantity - lineQuantity).abs() > 0.000001) throw StateError('Movement quantity differs from line');
      final movementId = await transaction.insert('stock_movements', {
        'document_id': documentId, 'document_line_id': line['id'],
        'product_id': line['product_id'], 'direction': expectedDirection,
        'quantity_base': quantity, 'created_by': approverId,
        'stock_location_id': movementStockLocationId,
        'created_at': movement['created_at']?.toString() ?? envelope.createdAt.toUtc().toIso8601String(),
      });
      await ids.ensureLocalIdentity(transaction: transaction, entityType: 'stock_movement',
        originDeviceId: envelope.originDeviceId, localId: movementId.toString(),
        syncUid: movementUid, createdAt: envelope.createdAt);
      final rawAllocations = movement['allocations'];
      if (rawAllocations is! List || rawAllocations.isEmpty) throw StateError('Stock movement has no FIFO allocations');
      var allocated = 0.0;
      for (final rawAllocation in rawAllocations) {
        if (rawAllocation is! Map) throw const FormatException('Invalid FIFO allocation');
        final allocation = Map<String, Object?>.from(rawAllocation);
        final allocationUid = allocation['allocation_uid']?.toString() ?? '';
        final batchUid = allocation['batch_uid']?.toString() ?? '';
        if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(allocationUid) || !RegExp(r'^[a-f0-9]{32}$').hasMatch(batchUid)) {
          throw const FormatException('FIFO allocation identity is invalid');
        }
        var batchLocal = await ids.findLocalId(database: transaction, entityType: 'stock_batch', syncUid: batchUid);
        int batchId;
        if (batchLocal == null) {
          if (kind != 'receipt' || allocation['receipt_document_uid'] != uid ||
              allocation['batch_product_sync_uid'] != (await transaction.query('products',
                columns: ['sync_uid'], where: 'id=?', whereArgs: [line['product_id']], limit: 1)).single['sync_uid']) {
            throw StateError('Referenced FIFO batch has not arrived');
          }
          final receiptLineUid = allocation['receipt_document_line_uid']?.toString() ?? '';
          final receiptLineLocal = await ids.findLocalId(database: transaction,
            entityType: 'document_line', syncUid: receiptLineUid);
          if (receiptLineLocal == null) throw StateError('Receipt batch source line is missing');
          batchId = await transaction.insert('stock_batches', {
            'product_id': line['product_id'], 'receipt_document_id': documentId,
            'receipt_document_line_id': int.parse(receiptLineLocal),
            'stock_location_id': doc['stock_location_id'],
            'expiry_date': allocation['batch_expiry_date'],
            'received_quantity_base': _positive(allocation['batch_received_quantity_base'], 'batch base quantity'),
            'received_quantity': _positive(allocation['batch_received_quantity'], 'batch quantity'),
            'unit_name_snapshot': allocation['batch_unit_name_snapshot']?.toString() ?? '',
            'factor_to_base_snapshot': _positive(allocation['batch_factor_to_base_snapshot'], 'batch factor'),
            'created_at': allocation['batch_created_at']?.toString() ?? envelope.createdAt.toUtc().toIso8601String(),
          });
          await ids.ensureLocalIdentity(transaction: transaction, entityType: 'stock_batch',
            originDeviceId: envelope.originDeviceId, localId: batchId.toString(),
            syncUid: batchUid, createdAt: envelope.createdAt);
        } else {
          batchId = int.parse(batchLocal);
        }
        final batchRows = await transaction.query('stock_batches', where: 'id=?', whereArgs: [batchId], limit: 1);
        if (batchRows.isEmpty || batchRows.single['product_id'] != line['product_id']) throw StateError('FIFO batch product mismatch');
        final qty = _positive(allocation['quantity_base'], 'FIFO quantity');
        final entered = _positive(allocation['entered_quantity'], 'FIFO entered quantity');
        final factor = _positive(allocation['factor_to_base_snapshot'], 'FIFO factor');
        if ((entered * factor - qty).abs() > 0.000001) throw StateError('FIFO quantity conversion mismatch');
        if (kind == 'return_in' || kind == 'return_out' || kind == 'adjustment') {
          final sourceLineId = line['reference_document_line_id'] as int?;
          if (sourceLineId == null) throw StateError('Return/reversal line has no original document line');
          final sourceLineRows = await transaction.query(
            'document_lines',
            columns: ['product_id'],
            where: 'id=? AND document_id=?',
            whereArgs: [sourceLineId, doc['reference_document_id']],
            limit: 1,
          );
          if (sourceLineRows.isEmpty || sourceLineRows.single['product_id'] != line['product_id']) {
            throw StateError('Return/reversal line does not match the referenced original invoice line');
          }
          final sourceDirection = kind == 'return_in'
              ? 'OUT'
              : kind == 'return_out'
                  ? 'IN'
                  : (adjustmentSourceKind == 'issue' ? 'OUT' : 'IN');
          final sourceRows = await transaction.rawQuery("""
            SELECT COALESCE(SUM(a.quantity_base),0) AS source_qty
            FROM stock_movement_allocations a
            JOIN stock_movements m ON m.id=a.stock_movement_id
            WHERE m.document_line_id=? AND m.direction=? AND a.batch_id=?
          """, [sourceLineId, sourceDirection, batchId]);
          final sourceQuantity = (sourceRows.single['source_qty'] as num).toDouble();
          if (sourceQuantity <= 0.000001) {
            throw StateError('Return FIFO batch is not part of the original document line');
          }
          if (kind == 'return_in' || (kind == 'adjustment' && adjustmentSourceKind == 'issue')) {
            final returnedRows = await transaction.rawQuery("""
              SELECT COALESCE(SUM(a.quantity_base),0) AS returned_qty
              FROM stock_movement_allocations a
              JOIN stock_movements m ON m.id=a.stock_movement_id
              JOIN documents d ON d.id=m.document_id
              JOIN document_lines rl ON rl.id=m.document_line_id
              WHERE d.kind IN ('return_in','adjustment')
                AND d.reference_document_id=? AND rl.reference_document_line_id=? AND a.batch_id=?
            """, [doc['reference_document_id'], sourceLineId, batchId]);
            final returned = (returnedRows.single['returned_qty'] as num).toDouble();
            if (qty > sourceQuantity - returned + 0.000001) {
              throw StateError('Return/reversal quantity exceeds the original sold batch quantity');
            }
          }
        }
        if (expectedDirection == 'OUT') {
          final available = await transaction.rawQuery("""
            SELECT b.received_quantity_base-COALESCE((SELECT SUM(CASE
              WHEN sm.direction='OUT' THEN a.quantity_base
              WHEN sm.direction='IN' AND sd.kind IN ('return_in','adjustment') THEN -a.quantity_base
              ELSE 0 END) FROM stock_movement_allocations a
              JOIN stock_movements sm ON sm.id=a.stock_movement_id
              JOIN documents sd ON sd.id=sm.document_id WHERE a.batch_id=b.id),0) AS qty
            FROM stock_batches b WHERE b.id=?
          """, [batchId]);
          if (available.isEmpty || qty > (available.single['qty'] as num).toDouble() + 0.000001) {
            throw StateError('FIFO allocation exceeds available stock');
          }
        }
        final allocationId = await transaction.insert('stock_movement_allocations', {
          'stock_movement_id': movementId, 'batch_id': batchId, 'quantity_base': qty,
          'entered_quantity': entered, 'unit_name_snapshot': allocation['unit_name_snapshot']?.toString() ?? '',
          'factor_to_base_snapshot': factor,
        });
        await ids.ensureLocalIdentity(transaction: transaction, entityType: 'stock_movement_allocation',
          originDeviceId: envelope.originDeviceId, localId: allocationId.toString(),
          syncUid: allocationUid, createdAt: envelope.createdAt);
        allocated += qty;
      }
      if ((allocated - quantity).abs() > 0.000001) throw StateError('FIFO allocation total differs from movement quantity');
    }
    if (seenLines.length != lines.length) throw StateError('Missing stock movement for one or more lines');
    final approvedAt = payload['approved_at']?.toString() ?? '';
    if (approvedAt.isEmpty) throw const FormatException('Missing approval timestamp');
    await transaction.update('documents', {
      'status': 'approved', 'approved_by': approverId, 'approved_at': approvedAt,
      'delivery_status': payload['delivery_status']?.toString() ?? 'not_ready',
    }, where: 'id=?', whereArgs: [documentId]);
    await _applyHistory(transaction, envelope, documentId);
    return {'applied': true, 'document_id': documentId, 'document_uid': uid, 'status': 'approved'};
  }

  Future<void> _applyHistory(DatabaseExecutor transaction, SyncTransactionEnvelope envelope, int documentId) async {
    final history = envelope.payload['approval_history'];
    if (history is! List) throw const FormatException('Invalid approval history');
    const ids = SyncEntityIdentityStore();
    for (final raw in history) {
      if (raw is! Map) throw const FormatException('Invalid approval history entry');
      final item = Map<String, Object?>.from(raw);
      final historyUid = item['history_uid']?.toString() ?? '';
      if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(historyUid)) throw const FormatException('Invalid history UID');
      if (await ids.findLocalId(database: transaction, entityType: 'approval_history', syncUid: historyUid) != null) continue;
      final username = item['actor_username']?.toString() ?? '';
      final users = await transaction.query('users', columns: ['id'], where: 'username=?', whereArgs: [username], limit: 1);
      if (users.isEmpty) throw StateError('Approval history actor is missing');
      final id = await transaction.insert('approval_history', {
        'document_id': documentId, 'action': item['action'], 'actor_id': users.single['id'],
        'actor_name_snapshot': item['actor_name_snapshot'], 'notes': item['notes'],
        'created_at': item['created_at']?.toString() ?? envelope.createdAt.toUtc().toIso8601String(),
      });
      await ids.ensureLocalIdentity(transaction: transaction, entityType: 'approval_history',
        originDeviceId: envelope.originDeviceId, localId: id.toString(), syncUid: historyUid, createdAt: envelope.createdAt);
    }
  }

  double _positive(Object? value, String label) {
    if (value is! num || !value.isFinite || value <= 0) throw FormatException('Invalid ' + label);
    return value.toDouble();
  }
}
