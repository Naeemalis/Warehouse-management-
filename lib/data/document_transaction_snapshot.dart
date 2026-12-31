import 'package:sqflite/sqflite.dart';

import 'sync_entity_identity_store.dart';

/// Builds a portable snapshot of one document aggregate.
///
/// Every local integer reference is replaced by a stable entity UID or by a
/// business key. The builder is read-only except for writing stable identity
/// mappings inside the caller's SQLite transaction.
class DocumentTransactionSnapshotBuilder {
  const DocumentTransactionSnapshotBuilder({
    this.identities = const SyncEntityIdentityStore(),
  });

  final SyncEntityIdentityStore identities;

  Future<Map<String, Object?>> build({
    required DatabaseExecutor transaction,
    required int documentId,
    required String originDeviceId,
  }) async {
    final docs = await transaction.query(
      'documents',
      where: 'id=?',
      whereArgs: [documentId],
      limit: 1,
    );
    if (docs.isEmpty) throw StateError('Document not found: $documentId');
    final doc = docs.single;
    final documentUid = await _uid(
      transaction, 'document', originDeviceId, documentId,
    );

    final partyType = doc['party_type']?.toString();
    final partyId = doc['party_id'] as int?;
    String? partyUid;
    if (partyType != null && partyId != null) {
      final table = switch (partyType) {
        'supplier' => 'suppliers',
        'customer' => 'customers',
        _ => null,
      };
      if (table == null) {
        throw StateError('Unsupported document party type: $partyType');
      }
      final parties = await transaction.query(
        table,
        columns: ['sync_uid'],
        where: 'id=?',
        whereArgs: [partyId],
        limit: 1,
      );
      if (parties.isEmpty || (parties.single['sync_uid']?.toString() ?? '').isEmpty) {
        throw StateError('Document party has no stable synchronization identity');
      }
      partyUid = parties.single['sync_uid'] as String;
    }

    String? stockLocationCode;
    final stockLocationId = doc['stock_location_id'] as int?;
    if (stockLocationId != null) {
      final locations = await transaction.query(
        'stock_locations',
        columns: ['code'],
        where: 'id=?',
        whereArgs: [stockLocationId],
        limit: 1,
      );
      if (locations.isEmpty || (locations.single['code']?.toString() ?? '').isEmpty) {
        throw StateError('Document stock location has no stable business code');
      }
      stockLocationCode = locations.single['code'] as String;
    }

    final createdBy = await _username(transaction, doc['created_by']);
    final approvedBy = await _username(transaction, doc['approved_by']);
    final referenceDocumentId = doc['reference_document_id'] as int?;
    final referenceDocumentUid = referenceDocumentId == null
        ? null
        : await _uid(transaction, 'document', originDeviceId, referenceDocumentId);

    final lines = await transaction.query(
      'document_lines',
      where: 'document_id=?',
      whereArgs: [documentId],
      orderBy: 'id ASC',
    );
    final lineSnapshots = <Map<String, Object?>>[];
    for (final line in lines) {
      final lineId = line['id'] as int;
      final lineUid = await _uid(
        transaction, 'document_line', originDeviceId, lineId,
      );
      final products = await transaction.query(
        'products',
        columns: ['sync_uid'],
        where: 'id=?',
        whereArgs: [line['product_id']],
        limit: 1,
      );
      if (products.isEmpty || (products.single['sync_uid']?.toString() ?? '').isEmpty) {
        throw StateError('Document line product has no stable synchronization identity');
      }
      final units = await transaction.query(
        'product_units',
        columns: ['sync_uid'],
        where: 'product_id=? AND unit_name=?',
        whereArgs: [line['product_id'], line['unit_name_snapshot']],
        limit: 1,
      );
      if (units.isEmpty || (units.single['sync_uid']?.toString() ?? '').isEmpty) {
        throw StateError('Document line unit has no stable synchronization identity');
      }
      final sourceLineId = line['reference_document_line_id'] as int?;
      final sourceLineUid = sourceLineId == null
          ? null
          : await _uid(transaction, 'document_line', originDeviceId, sourceLineId);
      final splits = await transaction.query(
        'document_line_expiry_splits',
        where: 'document_line_id=?',
        whereArgs: [lineId],
        orderBy: 'id ASC',
      );
      final splitSnapshots = <Map<String, Object?>>[];
      for (final split in splits) {
        final splitId = split['id'] as int;
        splitSnapshots.add({
          'split_uid': await _uid(
            transaction, 'document_line_expiry_split', originDeviceId, splitId,
          ),
          'expiry_date': split['expiry_date'],
          'entered_quantity': split['entered_quantity'],
          'unit_name_snapshot': split['unit_name_snapshot'],
          'factor_to_base_snapshot': split['factor_to_base_snapshot'],
          'quantity_base': split['quantity_base'],
          'created_at': split['created_at'],
        });
      }
      lineSnapshots.add({
        'line_uid': lineUid,
        'product_sync_uid': products.single['sync_uid'],
        'product_name_snapshot': line['product_name_snapshot'],
        'product_unit_sync_uid': units.single['sync_uid'],
        'unit_name_snapshot': line['unit_name_snapshot'],
        'entered_quantity': line['entered_quantity'],
        'factor_to_base_snapshot': line['factor_to_base_snapshot'],
        'base_quantity': line['base_quantity'],
        'unit_price_minor': line['unit_price_minor'],
        'packaging_note': line['packaging_note'],
        'reference_document_line_uid': sourceLineUid,
        'created_at': line['created_at'],
        'expiry_splits': splitSnapshots,
      });
    }

    final movements = await transaction.query(
      'stock_movements',
      where: 'document_id=?',
      whereArgs: [documentId],
      orderBy: 'id ASC',
    );
    final movementSnapshots = <Map<String, Object?>>[];
    for (final movement in movements) {
      final movementId = movement['id'] as int;
      final movementUid = await _uid(
        transaction, 'stock_movement', originDeviceId, movementId,
      );
      final movementLineUid = await _uid(
        transaction, 'document_line', originDeviceId,
        movement['document_line_id'] as int,
      );
      final products = await transaction.query(
        'products',
        columns: ['sync_uid'],
        where: 'id=?',
        whereArgs: [movement['product_id']],
        limit: 1,
      );
      if (products.isEmpty || products.single['sync_uid'] == null) {
        throw StateError('Stock movement product has no stable synchronization identity');
      }
      final allocations = await transaction.query(
        'stock_movement_allocations',
        where: 'stock_movement_id=?',
        whereArgs: [movementId],
        orderBy: 'id ASC',
      );
      final allocationSnapshots = <Map<String, Object?>>[];
      for (final allocation in allocations) {
        final allocationId = allocation['id'] as int;
        final batchId = allocation['batch_id'] as int;
        final batches = await transaction.query(
          'stock_batches',
          where: 'id=?',
          whereArgs: [batchId],
          limit: 1,
        );
        if (batches.isEmpty) throw StateError('Stock allocation batch not found');
        final batch = batches.single;
        final batchUid = await _uid(
          transaction, 'stock_batch', originDeviceId, batchId,
        );
        final batchLocationId = batch['stock_location_id'] as int?;
        String? batchLocationCode;
        if (batchLocationId != null) {
          final batchLocations = await transaction.query(
            'stock_locations',
            columns: ['code'],
            where: 'id=?',
            whereArgs: [batchLocationId],
            limit: 1,
          );
          if (batchLocations.isEmpty || batchLocations.single['code'] == null) {
            throw StateError('Stock batch location has no stable business code');
          }
          batchLocationCode = batchLocations.single['code'] as String;
        }
        final receiptDocumentUid = await _uid(
          transaction, 'document', originDeviceId,
          batch['receipt_document_id'] as int,
        );
        final receiptLineUid = await _uid(
          transaction, 'document_line', originDeviceId,
          batch['receipt_document_line_id'] as int,
        );
        final batchProduct = await transaction.query(
          'products',
          columns: ['sync_uid'],
          where: 'id=?',
          whereArgs: [batch['product_id']],
          limit: 1,
        );
        if (batchProduct.isEmpty || batchProduct.single['sync_uid'] == null) {
          throw StateError('Stock batch product has no stable synchronization identity');
        }
        allocationSnapshots.add({
          'allocation_uid': await _uid(
            transaction, 'stock_movement_allocation', originDeviceId, allocationId,
          ),
          'batch_uid': batchUid,
          'batch_product_sync_uid': batchProduct.single['sync_uid'],
          'receipt_document_uid': receiptDocumentUid,
          'receipt_document_line_uid': receiptLineUid,
          'batch_expiry_date': batch['expiry_date'],
          'batch_received_quantity_base': batch['received_quantity_base'],
          'batch_received_quantity': batch['received_quantity'],
          'batch_unit_name_snapshot': batch['unit_name_snapshot'],
          'batch_factor_to_base_snapshot': batch['factor_to_base_snapshot'],
          'batch_created_at': batch['created_at'],
          'batch_stock_location_code': batchLocationCode,
          'quantity_base': allocation['quantity_base'],
          'entered_quantity': allocation['entered_quantity'],
          'unit_name_snapshot': allocation['unit_name_snapshot'],
          'factor_to_base_snapshot': allocation['factor_to_base_snapshot'],
        });
      }
      movementSnapshots.add({
        'movement_uid': movementUid,
        'document_line_uid': movementLineUid,
        'product_sync_uid': products.single['sync_uid'],
        'direction': movement['direction'],
        'quantity_base': movement['quantity_base'],
        'created_by': await _username(transaction, movement['created_by']),
        'created_at': movement['created_at'],
        'allocations': allocationSnapshots,
      });
    }

    final history = await transaction.query(
      'approval_history',
      where: 'document_id=?',
      whereArgs: [documentId],
      orderBy: 'id ASC',
    );
    final historySnapshots = <Map<String, Object?>>[];
    for (final item in history) {
      final historyId = item['id'] as int;
      historySnapshots.add({
        'history_uid': await _uid(
          transaction, 'approval_history', originDeviceId, historyId,
        ),
        'action': item['action'],
        'actor_username': await _username(transaction, item['actor_id']),
        'actor_name_snapshot': item['actor_name_snapshot'],
        'notes': item['notes'],
        'created_at': item['created_at'],
      });
    }

    return <String, Object?>{
      'document_uid': documentUid,
      'document_no': doc['document_no'],
      'kind': doc['kind'],
      'document_type': doc['document_type'],
      'status': doc['status'],
      'party_type': partyType,
      'party_sync_uid': partyUid,
      'party_name_snapshot': doc['party_name_snapshot'],
      'notes': doc['notes'],
      'reference_document_uid': referenceDocumentUid,
      'stock_location_code': stockLocationCode,
      'created_by_username': createdBy,
      'created_at': doc['created_at'],
      'submitted_at': doc['submitted_at'],
      'approved_by_username': approvedBy,
      'approved_at': doc['approved_at'],
      'rejection_reason': doc['rejection_reason'],
      'delivery_status': doc['delivery_status'],
      'delivered_by_username': await _username(transaction, doc['delivered_by']),
      'delivered_at': doc['delivered_at'],
      'recipient_name': doc['recipient_name'],
      'recipient_signature_note': doc['recipient_signature_note'],
      'lines': lineSnapshots,
      'stock_movements': movementSnapshots,
      'approval_history': historySnapshots,
    };
  }

  Future<String> _uid(
    DatabaseExecutor transaction,
    String type,
    String originDeviceId,
    int localId,
  ) async {
    final existing = await identities.findUniqueLocalIdentity(
      database: transaction,
      entityType: type,
      localId: localId.toString(),
    );
    if (existing != null) return existing;
    return identities.ensureLocalIdentity(
      transaction: transaction,
      entityType: type,
      originDeviceId: originDeviceId,
      localId: localId.toString(),
    );
  }

  Future<String?> _username(DatabaseExecutor transaction, Object? userId) async {
    if (userId is! int) return null;
    final users = await transaction.query(
      'users',
      columns: ['username'],
      where: 'id=?',
      whereArgs: [userId],
      limit: 1,
    );
    return users.isEmpty ? null : users.single['username']?.toString();
  }
}
