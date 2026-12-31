import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import 'sync_transaction_envelope.dart';
import 'sync_entity_identity_store.dart';

/// Applies the first fully supported portable operations on the host.
/// Each business insert, cashbox trigger, inbox state transition, and central
/// sequence assignment is committed in one SQLite transaction.
class SyncTransactionApplier {
  const SyncTransactionApplier();

  Future<Map<String, Object?>> apply({
    required DatabaseExecutor transaction,
    required SyncTransactionEnvelope envelope,
    required int authenticatedActorId,
    int? centralSequence,
  }) async {
    final inboxRows = await transaction.query(
      'sync_transaction_inbox',
      where: 'transaction_uid=?',
      whereArgs: [envelope.transactionUid],
      limit: 1,
    );
    if (inboxRows.isEmpty) {
      throw StateError('Transaction must be durably received before application');
    }
    final inbox = inboxRows.single;
    if (inbox['origin_device_id'] != envelope.originDeviceId ||
        inbox['transaction_type'] != envelope.transactionType) {
      throw StateError('Inbox identity does not match the supplied envelope');
    }
    if (inbox['status'] == 'accepted') {
      return <String, Object?>{
        'status': 'accepted',
        'applied': true,
        'duplicate': true,
        'central_sequence': inbox['central_sequence'],
        'result': inbox['result_json'] == null
            ? null
            : jsonDecode(inbox['result_json'] as String),
      };
    }
    if (inbox['status'] != 'received') {
      throw StateError('Only received transactions can be applied');
    }


    final payload = envelope.payload;
    final partyType = envelope.transactionType == 'payment.customer_recorded'
        ? 'customer'
        : envelope.transactionType == 'payment.supplier_recorded'
            ? 'supplier'
            : null;

    Map<String, Object?> businessResult;
    if (partyType != null) {
      businessResult = await _applyPartyPayment(
        transaction: transaction,
        envelope: envelope,
        payload: payload,
        partyType: partyType,
        authenticatedActorId: authenticatedActorId,
      );
    } else if (envelope.transactionType == 'document.draft_created') {
      businessResult = await _applyDocumentDraft(
        transaction: transaction,
        envelope: envelope,
        payload: payload,
      );
    } else if (envelope.transactionType == 'document.submitted' ||
        envelope.transactionType == 'document.rejected' ||
        envelope.transactionType == 'document.approved' ||
        envelope.transactionType == 'document.delivered') {
      businessResult = await _applyDocumentLifecycle(
        transaction: transaction,
        envelope: envelope,
        payload: payload,
      );
    } else {
      return const <String, Object?>{
        'status': 'received',
        'applied': false,
        'reason': 'No business applier is registered for this operation',
      };
    }

    if (businessResult['applied'] != true) {
      return <String, Object?>{
        'status': 'received',
        'applied': false,
        'reason': businessResult['reason'] ?? 'Business dependencies are not available',
      };
    }

    final sequenceRows = await transaction.query(
      'sync_protocol_state',
      columns: ['state_value'],
      where: "state_key='central_sequence'",
      limit: 1,
    );
    if (sequenceRows.isEmpty) {
      throw StateError('Host central transaction sequence is not initialized');
    }
    final currentSequence =
        int.tryParse(sequenceRows.single['state_value']?.toString() ?? '');
    if (currentSequence == null || currentSequence < 0) {
      throw StateError('Host central transaction sequence is invalid');
    }
    final assignedSequence = centralSequence ?? (currentSequence + 1);
    if (assignedSequence <= currentSequence) {
      throw StateError('Central transaction sequence must advance monotonically');
    }
    await transaction.update(
      'sync_protocol_state',
      {'state_value': assignedSequence.toString()},
      where: "state_key='central_sequence'",
    );

    final result = Map<String, Object?>.from(businessResult)
      ..remove('applied')
      ..remove('reason');
    await transaction.update(
      'sync_transaction_inbox',
      {
        'status': 'accepted',
        'central_sequence': assignedSequence,
        'result_json': jsonEncode(result),
        'processed_at': DateTime.now().toUtc().toIso8601String(),
      },
      where: "transaction_uid=? AND status='received'",
      whereArgs: [envelope.transactionUid],
    );

    return <String, Object?>{
      'status': 'accepted',
      'applied': true,
      'duplicate': false,
      'central_sequence': assignedSequence,
      'result': result,
    };
  }

  Future<Map<String, Object?>> _applyPartyPayment({
    required DatabaseExecutor transaction,
    required SyncTransactionEnvelope envelope,
    required Map<String, Object?> payload,
    required String partyType,
    required int authenticatedActorId,
  }) async {
    final expectedPartyType = payload['party_type']?.toString();
    final partyUid = payload['party_sync_uid']?.toString() ?? '';
    final amountValue = payload['amount_minor'];
    final amountMinor = amountValue is int
        ? amountValue
        : amountValue is num && amountValue == amountValue.roundToDouble()
            ? amountValue.toInt()
            : 0;
    final paymentDate = payload['payment_date']?.toString() ?? '';
    final method = payload['payment_method']?.toString().trim() ?? '';
    final createdAt = payload['created_at']?.toString() ??
        envelope.createdAt.toUtc().toIso8601String();
    final referenceNo = payload['reference_no']?.toString();
    final notes = payload['notes']?.toString();

    if (expectedPartyType != partyType ||
        partyUid.isEmpty ||
        amountMinor <= 0 ||
        paymentDate.isEmpty ||
        method.isEmpty ||
        method.length > 40) {
      throw FormatException('Invalid $partyType payment payload');
    }

    final partyTable = partyType == 'customer' ? 'customers' : 'suppliers';
    final partyIdColumn = partyType == 'customer' ? 'customer_id' : 'supplier_id';
    final partyRows = await transaction.query(
      partyTable,
      columns: ['id'],
      where: 'sync_uid=?',
      whereArgs: [partyUid],
      limit: 1,
    );
    if (partyRows.isEmpty) {
      return <String, Object?>{
        'applied': false,
        'reason': 'Referenced $partyType is not present on the host',
      };
    }

    final actorRows = await transaction.query(
      'users',
      columns: ['id'],
      where: 'id=? AND is_active=1',
      whereArgs: [authenticatedActorId],
      limit: 1,
    );
    if (actorRows.isEmpty) {
      throw StateError('Authenticated employee is no longer active');
    }

    final paymentValues = <String, Object?>{
      partyIdColumn: partyRows.single['id'],
      'amount_minor': amountMinor,
      'payment_date': paymentDate,
      'payment_method': method,
      'reference_no': referenceNo,
      'notes': notes,
      'created_by': authenticatedActorId,
      'created_at': createdAt,
    };
    if (partyType == 'customer') {
      final dueMonth = payload['due_month']?.toString() ?? '';
      if (!RegExp(r'^\\d{4}-\\d{2}$').hasMatch(dueMonth)) {
        throw const FormatException('Invalid customer payment due month');
      }
      paymentValues['due_month'] = dueMonth;
    }

    final paymentTable =
        partyType == 'customer' ? 'customer_payments' : 'supplier_payments';
    final paymentId = await transaction.insert(paymentTable, paymentValues);
    final paymentUid = payload['payment_uid']?.toString() ?? '';
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(paymentUid)) {
      throw const FormatException('Invalid payment synchronization identity');
    }
    await const SyncEntityIdentityStore().ensureLocalIdentity(
      transaction: transaction,
      entityType: envelope.transactionType.replaceAll('.', '_'),
      originDeviceId: envelope.originDeviceId,
      localId: paymentId.toString(),
      syncUid: paymentUid,
      createdAt: envelope.createdAt,
    );

    return <String, Object?>{
      'applied': true,
      'payment_table': paymentTable,
      'payment_id': paymentId,
      'party_type': partyType,
      'party_id': partyRows.single['id'],
      'amount_minor': amountMinor,
      'payment_method': method,
    };
  }

  Future<Map<String, Object?>> _applyDocumentLifecycle({
    required DatabaseExecutor transaction,
    required SyncTransactionEnvelope envelope,
    required Map<String, Object?> payload,
  }) async {
    final uid = payload['document_uid']?.toString() ?? '';
    if (!RegExp(r'^[a-f0-9]{32}
    required DatabaseExecutor transaction,
    required SyncTransactionEnvelope envelope,
    required Map<String, Object?> payload,
  }) async {
    final documentUid = payload['document_uid']?.toString() ?? '';
    final documentNo = payload['document_no']?.toString().trim() ?? '';
    final kind = payload['kind']?.toString() ?? '';
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(documentUid) ||
        documentNo.isEmpty ||
        documentNo.length > 120 ||
        !{'receipt','issue','transfer','return_in','return_out','adjustment'}.contains(kind) ||
        payload['status'] != 'draft') {
      throw const FormatException('Invalid portable document draft');
    }

    final identities = const SyncEntityIdentityStore();
    final existingDocumentId = await identities.findLocalId(
      database: transaction,
      entityType: 'document',
      syncUid: documentUid,
    );
    if (existingDocumentId != null) {
      return <String, Object?>{
        'applied': false,
        'reason': 'Document identity already exists without a matching accepted transaction',
      };
    }

    final createdByUsername = payload['created_by_username']?.toString() ?? '';
    final users = await transaction.query(
      'users',
      columns: ['id'],
      where: 'username=? AND is_active=1',
      whereArgs: [createdByUsername],
      limit: 1,
    );
    if (users.isEmpty) {
      return <String, Object?>{
        'applied': false,
        'reason': 'Document creator is not available on the receiving device',
      };
    }

    final partyType = payload['party_type']?.toString();
    final partyUid = payload['party_sync_uid']?.toString();
    int? partyId;
    if (partyType != null || partyUid != null) {
      if (!{'customer','supplier'}.contains(partyType) ||
          partyUid == null || partyUid.isEmpty) {
        throw const FormatException('Unsupported or incomplete document party reference');
      }
      final partyTable = partyType == 'customer' ? 'customers' : 'suppliers';
      final parties = await transaction.query(
        partyTable,
        columns: ['id'],
        where: 'sync_uid=?',
        whereArgs: [partyUid],
        limit: 1,
      );
      if (parties.isEmpty) {
        return <String, Object?>{
          'applied': false,
          'reason': 'Referenced $partyType is not available on the receiving device',
        };
      }
      partyId = parties.single['id'] as int;
    }

    int? referenceDocumentId;
    final referenceDocumentUid = payload['reference_document_uid']?.toString();
    if (referenceDocumentUid != null && referenceDocumentUid.isNotEmpty) {
      final localId = await identities.findLocalId(
        database: transaction,
        entityType: 'document',
        syncUid: referenceDocumentUid,
      );
      if (localId == null) {
        return <String, Object?>{
          'applied': false,
          'reason': 'Referenced original document has not arrived yet',
        };
      }
      referenceDocumentId = int.tryParse(localId);
      if (referenceDocumentId == null) {
        throw StateError('Referenced document identity has an invalid local key');
      }
    }

    int? stockLocationId;
    final locationCode = payload['stock_location_code']?.toString();
    if (locationCode != null && locationCode.isNotEmpty) {
      final locations = await transaction.query(
        'stock_locations',
        columns: ['id'],
        where: 'code=? AND is_active=1',
        whereArgs: [locationCode],
        limit: 1,
      );
      if (locations.isEmpty) {
        return <String, Object?>{
          'applied': false,
          'reason': 'Stock location $locationCode is not available on the receiving device',
        };
      }
      stockLocationId = locations.single['id'] as int;
    }

    final rawLines = payload['lines'];
    if (rawLines is! List || rawLines.isEmpty) {
      throw const FormatException('Document draft must contain at least one line');
    }
    final rawMovements = payload['stock_movements'];
    if (rawMovements is! List || rawMovements.isNotEmpty) {
      throw const FormatException('A draft document cannot contain posted stock movements');
    }

    final now = payload['created_at']?.toString() ??
        envelope.createdAt.toUtc().toIso8601String();
    final documentId = await transaction.insert('documents', {
      'document_no': documentNo,
      'kind': kind,
      'document_type': payload['document_type']?.toString() ?? 'standard',
      'status': 'draft',
      'party_type': partyType,
      'party_id': partyId,
      'party_name_snapshot': payload['party_name_snapshot'],
      'notes': payload['notes'],
      'reference_document_id': referenceDocumentId,
      'stock_location_id': stockLocationId,
      'created_by': users.single['id'],
      'created_at': now,
      'submitted_at': null,
      'approved_by': null,
      'approved_at': null,
      'rejection_reason': null,
      'delivery_status': payload['delivery_status']?.toString() ?? 'not_ready',
      'delivered_by': null,
      'delivered_at': null,
      'recipient_name': null,
      'recipient_signature_note': null,
    });
    await identities.ensureLocalIdentity(
      transaction: transaction,
      entityType: 'document',
      originDeviceId: envelope.originDeviceId,
      localId: documentId.toString(),
      syncUid: documentUid,
      createdAt: envelope.createdAt,
    );

    var lineCount = 0;
    for (final rawLine in rawLines) {
      if (rawLine is! Map) {
        throw const FormatException('Invalid document line snapshot');
      }
      final line = Map<String, Object?>.from(rawLine);
      final lineUid = line['line_uid']?.toString() ?? '';
      final productUid = line['product_sync_uid']?.toString() ?? '';
      final unitUid = line['product_unit_sync_uid']?.toString() ?? '';
      if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(lineUid) ||
          !RegExp(r'^[a-f0-9]{32}$').hasMatch(productUid) ||
          !RegExp(r'^[a-f0-9]{32}$').hasMatch(unitUid)) {
        throw const FormatException('Document line is missing a stable identity');
      }
      final products = await transaction.query(
        'products',
        columns: ['id'],
        where: 'sync_uid=? AND is_active=1',
        whereArgs: [productUid],
        limit: 1,
      );
      if (products.isEmpty) {
        throw StateError('A referenced product has not arrived on the receiving device');
      }
      final productId = products.single['id'] as int;
      final units = await transaction.query(
        'product_units',
        columns: ['id'],
        where: 'sync_uid=? AND product_id=? AND is_active=1',
        whereArgs: [unitUid, productId],
        limit: 1,
      );
      if (units.isEmpty) {
        throw StateError('A referenced product unit has not arrived on the receiving device');
      }

      int? sourceLineId;
      final sourceLineUid = line['reference_document_line_uid']?.toString();
      if (sourceLineUid != null && sourceLineUid.isNotEmpty) {
        final sourceLocalId = await identities.findLocalId(
          database: transaction,
          entityType: 'document_line',
          syncUid: sourceLineUid,
        );
        if (sourceLocalId == null) {
          throw StateError('Referenced original document line has not arrived yet');
        }
        sourceLineId = int.tryParse(sourceLocalId);
        if (sourceLineId == null) {
          throw StateError('Referenced document line identity has an invalid local key');
        }
      }

      final enteredQuantity = _positiveNumber(line['entered_quantity'], 'entered quantity');
      final factor = _positiveNumber(line['factor_to_base_snapshot'], 'unit conversion');
      final baseQuantity = _positiveNumber(line['base_quantity'], 'base quantity');
      final lineId = await transaction.insert('document_lines', {
        'document_id': documentId,
        'product_id': productId,
        'product_name_snapshot': line['product_name_snapshot']?.toString() ?? '',
        'unit_name_snapshot': line['unit_name_snapshot']?.toString() ?? '',
        'entered_quantity': enteredQuantity,
        'factor_to_base_snapshot': factor,
        'base_quantity': baseQuantity,
        'unit_price_minor': _nonNegativeInteger(line['unit_price_minor'], 'unit price'),
        'packaging_note': line['packaging_note'],
        'created_at': line['created_at']?.toString() ?? now,
        'reference_document_line_id': sourceLineId,
      });
      await identities.ensureLocalIdentity(
        transaction: transaction,
        entityType: 'document_line',
        originDeviceId: envelope.originDeviceId,
        localId: lineId.toString(),
        syncUid: lineUid,
        createdAt: envelope.createdAt,
      );
      lineCount++;

      final rawSplits = line['expiry_splits'];
      if (rawSplits is! List) {
        throw const FormatException('Invalid expiry split collection');
      }
      var splitTotal = 0.0;
      for (final rawSplit in rawSplits) {
        if (rawSplit is! Map) {
          throw const FormatException('Invalid expiry split snapshot');
        }
        final split = Map<String, Object?>.from(rawSplit);
        final splitUid = split['split_uid']?.toString() ?? '';
        if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(splitUid)) {
          throw const FormatException('Expiry split is missing a stable identity');
        }
        final splitQty = _positiveNumber(split['quantity_base'], 'expiry split quantity');
        splitTotal += splitQty;
        final splitId = await transaction.insert('document_line_expiry_splits', {
          'document_line_id': lineId,
          'expiry_date': split['expiry_date'],
          'entered_quantity': _positiveNumber(split['entered_quantity'], 'expiry split entered quantity'),
          'unit_name_snapshot': split['unit_name_snapshot']?.toString() ?? '',
          'factor_to_base_snapshot': _positiveNumber(split['factor_to_base_snapshot'], 'expiry split unit conversion'),
          'quantity_base': splitQty,
          'created_at': split['created_at']?.toString() ?? now,
        });
        await identities.ensureLocalIdentity(
          transaction: transaction,
          entityType: 'document_line_expiry_split',
          originDeviceId: envelope.originDeviceId,
          localId: splitId.toString(),
          syncUid: splitUid,
          createdAt: envelope.createdAt,
        );
      }
      if (rawSplits.isNotEmpty && (splitTotal - baseQuantity).abs() > 0.000001) {
        throw StateError('Expiry split quantities do not equal their document line quantity');
      }
    }

    return <String, Object?>{
      'applied': true,
      'document_id': documentId,
      'document_uid': documentUid,
      'line_count': lineCount,
      'status': 'draft',
    };
  }

  double _positiveNumber(Object? value, String label) {
    if (value is! num || !value.isFinite || value <= 0) {
      throw FormatException('Invalid $label');
    }
    return value.toDouble();
  }

  int _nonNegativeInteger(Object? value, String label) {
    if (value is! num || value < 0 || value != value.roundToDouble()) {
      throw FormatException('Invalid $label');
    }
    return value.toInt();
  }
}
).hasMatch(uid)) {
      throw const FormatException('Invalid document lifecycle identity');
    }
    final identities = const SyncEntityIdentityStore();
    final localId = await identities.findLocalId(
      database: transaction, entityType: 'document', syncUid: uid,
    );
    if (localId == null) {
      return {'applied': false, 'reason': 'Document draft has not arrived yet'};
    }
    final documentId = int.tryParse(localId);
    if (documentId == null) throw StateError('Invalid local document identity');
    final docs = await transaction.query(
      'documents', where: 'id=?', whereArgs: [documentId], limit: 1,
    );
    if (docs.isEmpty) throw StateError('Document identity points to a missing row');
    final document = docs.single;
    final type = envelope.transactionType;

    if (type == 'document.submitted') {
      if (document['status'] != 'draft' || payload['status'] != 'pending_approval') {
        throw StateError('Invalid document submission transition');
      }
      final submittedAt = payload['submitted_at']?.toString() ?? '';
      if (submittedAt.isEmpty) throw const FormatException('Missing submission timestamp');
      await transaction.update('documents', {
        'status': 'pending_approval', 'submitted_at': submittedAt,
      }, where: 'id=?', whereArgs: [documentId]);
      await _applyApprovalHistorySnapshot(
        transaction: transaction, envelope: envelope,
        documentId: documentId, payload: payload,
      );
    } else if (type == 'document.rejected') {
      if (document['status'] != 'pending_approval' || payload['status'] != 'rejected') {
        throw StateError('Invalid document rejection transition');
      }
      final reason = payload['rejection_reason']?.toString().trim() ?? '';
      if (reason.isEmpty) throw const FormatException('A rejection reason is required');
      await transaction.update('documents', {
        'status': 'rejected', 'rejection_reason': reason,
      }, where: 'id=?', whereArgs: [documentId]);
      await _applyApprovalHistorySnapshot(
        transaction: transaction, envelope: envelope,
        documentId: documentId, payload: payload,
      );
    } else if (type == 'document.approved') {
      if (document['status'] != 'pending_approval' || payload['status'] != 'approved') {
        throw StateError('Only a pending document can be approved on a replica');
      }
      final kind = document['kind']?.toString() ?? '';
      if (!{'receipt', 'issue', 'return_in', 'return_out'}.contains(kind)) {
        throw StateError('Unsupported document kind for stock posting: $kind');
      }
      final approvedBy = payload['approved_by_username']?.toString() ?? '';
      final actors = await transaction.query(
        'users', columns: ['id'],
        where: 'username=? AND is_active=1', whereArgs: [approvedBy], limit: 1,
      );
      if (actors.isEmpty) {
        return {'applied': false, 'reason': 'Approving employee is not available on this device'};
      }
      final approverId = actors.single['id'] as int;
      final lines = await transaction.query(
        'document_lines', where: 'document_id=?',
        whereArgs: [documentId], orderBy: 'id ASC',
      );
      if (lines.isEmpty) throw StateError('Cannot apply approval for an empty document');
      final rawMovements = payload['stock_movements'];
      if (rawMovements is! List || rawMovements.length != lines.length) {
        throw const FormatException('Approved document movement count does not match its lines');
      }
      final expectedDirection = (kind == 'receipt' || kind == 'return_in') ? 'IN' : 'OUT';
      final lineByUid = <String, Map<String, Object?>>{};
      for (final line in lines) {
        final lineUid = await identities.findUniqueLocalIdentity(
          database: transaction, entityType: 'document_line',
          localId: line['id'].toString(),
        );
        if (lineUid == null) throw StateError('Approved document line has no stable identity');
        lineByUid[lineUid] = line;
      }
      final seenLineUids = <String>{};
      for (final rawMovement in rawMovements) {
        if (rawMovement is! Map) throw const FormatException('Invalid stock movement snapshot');
        final movement = Map<String, Object?>.from(rawMovement);
        final movementUid = movement['movement_uid']?.toString() ?? '';
        final lineUid = movement['document_line_uid']?.toString() ?? '';
        final productUid = movement['product_sync_uid']?.toString() ?? '';
        if (!RegExp(r'^[a-f0-9]{32}
    required DatabaseExecutor transaction,
    required SyncTransactionEnvelope envelope,
    required Map<String, Object?> payload,
  }) async {
    final documentUid = payload['document_uid']?.toString() ?? '';
    final documentNo = payload['document_no']?.toString().trim() ?? '';
    final kind = payload['kind']?.toString() ?? '';
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(documentUid) ||
        documentNo.isEmpty ||
        documentNo.length > 120 ||
        !{'receipt','issue','transfer','return_in','return_out','adjustment'}.contains(kind) ||
        payload['status'] != 'draft') {
      throw const FormatException('Invalid portable document draft');
    }

    final identities = const SyncEntityIdentityStore();
    final existingDocumentId = await identities.findLocalId(
      database: transaction,
      entityType: 'document',
      syncUid: documentUid,
    );
    if (existingDocumentId != null) {
      return <String, Object?>{
        'applied': false,
        'reason': 'Document identity already exists without a matching accepted transaction',
      };
    }

    final createdByUsername = payload['created_by_username']?.toString() ?? '';
    final users = await transaction.query(
      'users',
      columns: ['id'],
      where: 'username=? AND is_active=1',
      whereArgs: [createdByUsername],
      limit: 1,
    );
    if (users.isEmpty) {
      return <String, Object?>{
        'applied': false,
        'reason': 'Document creator is not available on the receiving device',
      };
    }

    final partyType = payload['party_type']?.toString();
    final partyUid = payload['party_sync_uid']?.toString();
    int? partyId;
    if (partyType != null || partyUid != null) {
      if (!{'customer','supplier'}.contains(partyType) ||
          partyUid == null || partyUid.isEmpty) {
        throw const FormatException('Unsupported or incomplete document party reference');
      }
      final partyTable = partyType == 'customer' ? 'customers' : 'suppliers';
      final parties = await transaction.query(
        partyTable,
        columns: ['id'],
        where: 'sync_uid=?',
        whereArgs: [partyUid],
        limit: 1,
      );
      if (parties.isEmpty) {
        return <String, Object?>{
          'applied': false,
          'reason': 'Referenced $partyType is not available on the receiving device',
        };
      }
      partyId = parties.single['id'] as int;
    }

    int? referenceDocumentId;
    final referenceDocumentUid = payload['reference_document_uid']?.toString();
    if (referenceDocumentUid != null && referenceDocumentUid.isNotEmpty) {
      final localId = await identities.findLocalId(
        database: transaction,
        entityType: 'document',
        syncUid: referenceDocumentUid,
      );
      if (localId == null) {
        return <String, Object?>{
          'applied': false,
          'reason': 'Referenced original document has not arrived yet',
        };
      }
      referenceDocumentId = int.tryParse(localId);
      if (referenceDocumentId == null) {
        throw StateError('Referenced document identity has an invalid local key');
      }
    }

    int? stockLocationId;
    final locationCode = payload['stock_location_code']?.toString();
    if (locationCode != null && locationCode.isNotEmpty) {
      final locations = await transaction.query(
        'stock_locations',
        columns: ['id'],
        where: 'code=? AND is_active=1',
        whereArgs: [locationCode],
        limit: 1,
      );
      if (locations.isEmpty) {
        return <String, Object?>{
          'applied': false,
          'reason': 'Stock location $locationCode is not available on the receiving device',
        };
      }
      stockLocationId = locations.single['id'] as int;
    }

    final rawLines = payload['lines'];
    if (rawLines is! List || rawLines.isEmpty) {
      throw const FormatException('Document draft must contain at least one line');
    }
    final rawMovements = payload['stock_movements'];
    if (rawMovements is! List || rawMovements.isNotEmpty) {
      throw const FormatException('A draft document cannot contain posted stock movements');
    }

    final now = payload['created_at']?.toString() ??
        envelope.createdAt.toUtc().toIso8601String();
    final documentId = await transaction.insert('documents', {
      'document_no': documentNo,
      'kind': kind,
      'document_type': payload['document_type']?.toString() ?? 'standard',
      'status': 'draft',
      'party_type': partyType,
      'party_id': partyId,
      'party_name_snapshot': payload['party_name_snapshot'],
      'notes': payload['notes'],
      'reference_document_id': referenceDocumentId,
      'stock_location_id': stockLocationId,
      'created_by': users.single['id'],
      'created_at': now,
      'submitted_at': null,
      'approved_by': null,
      'approved_at': null,
      'rejection_reason': null,
      'delivery_status': payload['delivery_status']?.toString() ?? 'not_ready',
      'delivered_by': null,
      'delivered_at': null,
      'recipient_name': null,
      'recipient_signature_note': null,
    });
    await identities.ensureLocalIdentity(
      transaction: transaction,
      entityType: 'document',
      originDeviceId: envelope.originDeviceId,
      localId: documentId.toString(),
      syncUid: documentUid,
      createdAt: envelope.createdAt,
    );

    var lineCount = 0;
    for (final rawLine in rawLines) {
      if (rawLine is! Map) {
        throw const FormatException('Invalid document line snapshot');
      }
      final line = Map<String, Object?>.from(rawLine);
      final lineUid = line['line_uid']?.toString() ?? '';
      final productUid = line['product_sync_uid']?.toString() ?? '';
      final unitUid = line['product_unit_sync_uid']?.toString() ?? '';
      if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(lineUid) ||
          !RegExp(r'^[a-f0-9]{32}$').hasMatch(productUid) ||
          !RegExp(r'^[a-f0-9]{32}$').hasMatch(unitUid)) {
        throw const FormatException('Document line is missing a stable identity');
      }
      final products = await transaction.query(
        'products',
        columns: ['id'],
        where: 'sync_uid=? AND is_active=1',
        whereArgs: [productUid],
        limit: 1,
      );
      if (products.isEmpty) {
        throw StateError('A referenced product has not arrived on the receiving device');
      }
      final productId = products.single['id'] as int;
      final units = await transaction.query(
        'product_units',
        columns: ['id'],
        where: 'sync_uid=? AND product_id=? AND is_active=1',
        whereArgs: [unitUid, productId],
        limit: 1,
      );
      if (units.isEmpty) {
        throw StateError('A referenced product unit has not arrived on the receiving device');
      }

      int? sourceLineId;
      final sourceLineUid = line['reference_document_line_uid']?.toString();
      if (sourceLineUid != null && sourceLineUid.isNotEmpty) {
        final sourceLocalId = await identities.findLocalId(
          database: transaction,
          entityType: 'document_line',
          syncUid: sourceLineUid,
        );
        if (sourceLocalId == null) {
          throw StateError('Referenced original document line has not arrived yet');
        }
        sourceLineId = int.tryParse(sourceLocalId);
        if (sourceLineId == null) {
          throw StateError('Referenced document line identity has an invalid local key');
        }
      }

      final enteredQuantity = _positiveNumber(line['entered_quantity'], 'entered quantity');
      final factor = _positiveNumber(line['factor_to_base_snapshot'], 'unit conversion');
      final baseQuantity = _positiveNumber(line['base_quantity'], 'base quantity');
      final lineId = await transaction.insert('document_lines', {
        'document_id': documentId,
        'product_id': productId,
        'product_name_snapshot': line['product_name_snapshot']?.toString() ?? '',
        'unit_name_snapshot': line['unit_name_snapshot']?.toString() ?? '',
        'entered_quantity': enteredQuantity,
        'factor_to_base_snapshot': factor,
        'base_quantity': baseQuantity,
        'unit_price_minor': _nonNegativeInteger(line['unit_price_minor'], 'unit price'),
        'packaging_note': line['packaging_note'],
        'created_at': line['created_at']?.toString() ?? now,
        'reference_document_line_id': sourceLineId,
      });
      await identities.ensureLocalIdentity(
        transaction: transaction,
        entityType: 'document_line',
        originDeviceId: envelope.originDeviceId,
        localId: lineId.toString(),
        syncUid: lineUid,
        createdAt: envelope.createdAt,
      );
      lineCount++;

      final rawSplits = line['expiry_splits'];
      if (rawSplits is! List) {
        throw const FormatException('Invalid expiry split collection');
      }
      var splitTotal = 0.0;
      for (final rawSplit in rawSplits) {
        if (rawSplit is! Map) {
          throw const FormatException('Invalid expiry split snapshot');
        }
        final split = Map<String, Object?>.from(rawSplit);
        final splitUid = split['split_uid']?.toString() ?? '';
        if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(splitUid)) {
          throw const FormatException('Expiry split is missing a stable identity');
        }
        final splitQty = _positiveNumber(split['quantity_base'], 'expiry split quantity');
        splitTotal += splitQty;
        final splitId = await transaction.insert('document_line_expiry_splits', {
          'document_line_id': lineId,
          'expiry_date': split['expiry_date'],
          'entered_quantity': _positiveNumber(split['entered_quantity'], 'expiry split entered quantity'),
          'unit_name_snapshot': split['unit_name_snapshot']?.toString() ?? '',
          'factor_to_base_snapshot': _positiveNumber(split['factor_to_base_snapshot'], 'expiry split unit conversion'),
          'quantity_base': splitQty,
          'created_at': split['created_at']?.toString() ?? now,
        });
        await identities.ensureLocalIdentity(
          transaction: transaction,
          entityType: 'document_line_expiry_split',
          originDeviceId: envelope.originDeviceId,
          localId: splitId.toString(),
          syncUid: splitUid,
          createdAt: envelope.createdAt,
        );
      }
      if (rawSplits.isNotEmpty && (splitTotal - baseQuantity).abs() > 0.000001) {
        throw StateError('Expiry split quantities do not equal their document line quantity');
      }
    }

    return <String, Object?>{
      'applied': true,
      'document_id': documentId,
      'document_uid': documentUid,
      'line_count': lineCount,
      'status': 'draft',
    };
  }

  double _positiveNumber(Object? value, String label) {
    if (value is! num || !value.isFinite || value <= 0) {
      throw FormatException('Invalid $label');
    }
    return value.toDouble();
  }

  int _nonNegativeInteger(Object? value, String label) {
    if (value is! num || value < 0 || value != value.roundToDouble()) {
      throw FormatException('Invalid $label');
    }
    return value.toInt();
  }
}
).hasMatch(movementUid) ||
            movement['direction'] != expectedDirection ||
            !seenLineUids.add(lineUid)) {
          throw const FormatException('Invalid or duplicate approved stock movement');
        }
        final line = lineByUid[lineUid];
        if (line == null) throw StateError('Stock movement references an unknown document line');
        final product = await transaction.query(
          'products', columns: ['id', 'sync_uid'],
          where: 'id=?', whereArgs: [line['product_id']], limit: 1,
        );
        if (product.isEmpty || product.single['sync_uid'] != productUid) {
          throw StateError('Stock movement product does not match its document line');
        }
        final quantity = _positiveNumber(movement['quantity_base'], 'movement quantity');
        final lineQuantity = (line['base_quantity'] as num).toDouble();
        if ((quantity - lineQuantity).abs() > 0.000001) {
          throw StateError('Stock movement quantity differs from its document line');
        }
        final movementId = await transaction.insert('stock_movements', {
          'document_id': documentId,
          'document_line_id': line['id'],
          'product_id': line['product_id'],
          'direction': expectedDirection,
          'quantity_base': quantity,
          'created_by': approverId,
          'created_at': movement['created_at']?.toString() ??
              envelope.createdAt.toUtc().toIso8601String(),
        });
        await identities.ensureLocalIdentity(
          transaction: transaction, entityType: 'stock_movement',
          originDeviceId: envelope.originDeviceId, localId: movementId.toString(),
          syncUid: movementUid, createdAt: envelope.createdAt,
        );
        final allocations = movement['allocations'];
        if (allocations is! List || allocations.isEmpty) {
          throw const FormatException('Approved stock movement has no FIFO allocations');
        }
        var allocatedTotal = 0.0;
        for (final rawAllocation in allocations) {
          if (rawAllocation is! Map) throw const FormatException('Invalid FIFO allocation');
          final allocation = Map<String, Object?>.from(rawAllocation);
          final allocationUid = allocation['allocation_uid']?.toString() ?? '';
          final batchUid = allocation['batch_uid']?.toString() ?? '';
          if (!RegExp(r'^[a-f0-9]{32}
    required DatabaseExecutor transaction,
    required SyncTransactionEnvelope envelope,
    required Map<String, Object?> payload,
  }) async {
    final documentUid = payload['document_uid']?.toString() ?? '';
    final documentNo = payload['document_no']?.toString().trim() ?? '';
    final kind = payload['kind']?.toString() ?? '';
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(documentUid) ||
        documentNo.isEmpty ||
        documentNo.length > 120 ||
        !{'receipt','issue','transfer','return_in','return_out','adjustment'}.contains(kind) ||
        payload['status'] != 'draft') {
      throw const FormatException('Invalid portable document draft');
    }

    final identities = const SyncEntityIdentityStore();
    final existingDocumentId = await identities.findLocalId(
      database: transaction,
      entityType: 'document',
      syncUid: documentUid,
    );
    if (existingDocumentId != null) {
      return <String, Object?>{
        'applied': false,
        'reason': 'Document identity already exists without a matching accepted transaction',
      };
    }

    final createdByUsername = payload['created_by_username']?.toString() ?? '';
    final users = await transaction.query(
      'users',
      columns: ['id'],
      where: 'username=? AND is_active=1',
      whereArgs: [createdByUsername],
      limit: 1,
    );
    if (users.isEmpty) {
      return <String, Object?>{
        'applied': false,
        'reason': 'Document creator is not available on the receiving device',
      };
    }

    final partyType = payload['party_type']?.toString();
    final partyUid = payload['party_sync_uid']?.toString();
    int? partyId;
    if (partyType != null || partyUid != null) {
      if (!{'customer','supplier'}.contains(partyType) ||
          partyUid == null || partyUid.isEmpty) {
        throw const FormatException('Unsupported or incomplete document party reference');
      }
      final partyTable = partyType == 'customer' ? 'customers' : 'suppliers';
      final parties = await transaction.query(
        partyTable,
        columns: ['id'],
        where: 'sync_uid=?',
        whereArgs: [partyUid],
        limit: 1,
      );
      if (parties.isEmpty) {
        return <String, Object?>{
          'applied': false,
          'reason': 'Referenced $partyType is not available on the receiving device',
        };
      }
      partyId = parties.single['id'] as int;
    }

    int? referenceDocumentId;
    final referenceDocumentUid = payload['reference_document_uid']?.toString();
    if (referenceDocumentUid != null && referenceDocumentUid.isNotEmpty) {
      final localId = await identities.findLocalId(
        database: transaction,
        entityType: 'document',
        syncUid: referenceDocumentUid,
      );
      if (localId == null) {
        return <String, Object?>{
          'applied': false,
          'reason': 'Referenced original document has not arrived yet',
        };
      }
      referenceDocumentId = int.tryParse(localId);
      if (referenceDocumentId == null) {
        throw StateError('Referenced document identity has an invalid local key');
      }
    }

    int? stockLocationId;
    final locationCode = payload['stock_location_code']?.toString();
    if (locationCode != null && locationCode.isNotEmpty) {
      final locations = await transaction.query(
        'stock_locations',
        columns: ['id'],
        where: 'code=? AND is_active=1',
        whereArgs: [locationCode],
        limit: 1,
      );
      if (locations.isEmpty) {
        return <String, Object?>{
          'applied': false,
          'reason': 'Stock location $locationCode is not available on the receiving device',
        };
      }
      stockLocationId = locations.single['id'] as int;
    }

    final rawLines = payload['lines'];
    if (rawLines is! List || rawLines.isEmpty) {
      throw const FormatException('Document draft must contain at least one line');
    }
    final rawMovements = payload['stock_movements'];
    if (rawMovements is! List || rawMovements.isNotEmpty) {
      throw const FormatException('A draft document cannot contain posted stock movements');
    }

    final now = payload['created_at']?.toString() ??
        envelope.createdAt.toUtc().toIso8601String();
    final documentId = await transaction.insert('documents', {
      'document_no': documentNo,
      'kind': kind,
      'document_type': payload['document_type']?.toString() ?? 'standard',
      'status': 'draft',
      'party_type': partyType,
      'party_id': partyId,
      'party_name_snapshot': payload['party_name_snapshot'],
      'notes': payload['notes'],
      'reference_document_id': referenceDocumentId,
      'stock_location_id': stockLocationId,
      'created_by': users.single['id'],
      'created_at': now,
      'submitted_at': null,
      'approved_by': null,
      'approved_at': null,
      'rejection_reason': null,
      'delivery_status': payload['delivery_status']?.toString() ?? 'not_ready',
      'delivered_by': null,
      'delivered_at': null,
      'recipient_name': null,
      'recipient_signature_note': null,
    });
    await identities.ensureLocalIdentity(
      transaction: transaction,
      entityType: 'document',
      originDeviceId: envelope.originDeviceId,
      localId: documentId.toString(),
      syncUid: documentUid,
      createdAt: envelope.createdAt,
    );

    var lineCount = 0;
    for (final rawLine in rawLines) {
      if (rawLine is! Map) {
        throw const FormatException('Invalid document line snapshot');
      }
      final line = Map<String, Object?>.from(rawLine);
      final lineUid = line['line_uid']?.toString() ?? '';
      final productUid = line['product_sync_uid']?.toString() ?? '';
      final unitUid = line['product_unit_sync_uid']?.toString() ?? '';
      if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(lineUid) ||
          !RegExp(r'^[a-f0-9]{32}$').hasMatch(productUid) ||
          !RegExp(r'^[a-f0-9]{32}$').hasMatch(unitUid)) {
        throw const FormatException('Document line is missing a stable identity');
      }
      final products = await transaction.query(
        'products',
        columns: ['id'],
        where: 'sync_uid=? AND is_active=1',
        whereArgs: [productUid],
        limit: 1,
      );
      if (products.isEmpty) {
        throw StateError('A referenced product has not arrived on the receiving device');
      }
      final productId = products.single['id'] as int;
      final units = await transaction.query(
        'product_units',
        columns: ['id'],
        where: 'sync_uid=? AND product_id=? AND is_active=1',
        whereArgs: [unitUid, productId],
        limit: 1,
      );
      if (units.isEmpty) {
        throw StateError('A referenced product unit has not arrived on the receiving device');
      }

      int? sourceLineId;
      final sourceLineUid = line['reference_document_line_uid']?.toString();
      if (sourceLineUid != null && sourceLineUid.isNotEmpty) {
        final sourceLocalId = await identities.findLocalId(
          database: transaction,
          entityType: 'document_line',
          syncUid: sourceLineUid,
        );
        if (sourceLocalId == null) {
          throw StateError('Referenced original document line has not arrived yet');
        }
        sourceLineId = int.tryParse(sourceLocalId);
        if (sourceLineId == null) {
          throw StateError('Referenced document line identity has an invalid local key');
        }
      }

      final enteredQuantity = _positiveNumber(line['entered_quantity'], 'entered quantity');
      final factor = _positiveNumber(line['factor_to_base_snapshot'], 'unit conversion');
      final baseQuantity = _positiveNumber(line['base_quantity'], 'base quantity');
      final lineId = await transaction.insert('document_lines', {
        'document_id': documentId,
        'product_id': productId,
        'product_name_snapshot': line['product_name_snapshot']?.toString() ?? '',
        'unit_name_snapshot': line['unit_name_snapshot']?.toString() ?? '',
        'entered_quantity': enteredQuantity,
        'factor_to_base_snapshot': factor,
        'base_quantity': baseQuantity,
        'unit_price_minor': _nonNegativeInteger(line['unit_price_minor'], 'unit price'),
        'packaging_note': line['packaging_note'],
        'created_at': line['created_at']?.toString() ?? now,
        'reference_document_line_id': sourceLineId,
      });
      await identities.ensureLocalIdentity(
        transaction: transaction,
        entityType: 'document_line',
        originDeviceId: envelope.originDeviceId,
        localId: lineId.toString(),
        syncUid: lineUid,
        createdAt: envelope.createdAt,
      );
      lineCount++;

      final rawSplits = line['expiry_splits'];
      if (rawSplits is! List) {
        throw const FormatException('Invalid expiry split collection');
      }
      var splitTotal = 0.0;
      for (final rawSplit in rawSplits) {
        if (rawSplit is! Map) {
          throw const FormatException('Invalid expiry split snapshot');
        }
        final split = Map<String, Object?>.from(rawSplit);
        final splitUid = split['split_uid']?.toString() ?? '';
        if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(splitUid)) {
          throw const FormatException('Expiry split is missing a stable identity');
        }
        final splitQty = _positiveNumber(split['quantity_base'], 'expiry split quantity');
        splitTotal += splitQty;
        final splitId = await transaction.insert('document_line_expiry_splits', {
          'document_line_id': lineId,
          'expiry_date': split['expiry_date'],
          'entered_quantity': _positiveNumber(split['entered_quantity'], 'expiry split entered quantity'),
          'unit_name_snapshot': split['unit_name_snapshot']?.toString() ?? '',
          'factor_to_base_snapshot': _positiveNumber(split['factor_to_base_snapshot'], 'expiry split unit conversion'),
          'quantity_base': splitQty,
          'created_at': split['created_at']?.toString() ?? now,
        });
        await identities.ensureLocalIdentity(
          transaction: transaction,
          entityType: 'document_line_expiry_split',
          originDeviceId: envelope.originDeviceId,
          localId: splitId.toString(),
          syncUid: splitUid,
          createdAt: envelope.createdAt,
        );
      }
      if (rawSplits.isNotEmpty && (splitTotal - baseQuantity).abs() > 0.000001) {
        throw StateError('Expiry split quantities do not equal their document line quantity');
      }
    }

    return <String, Object?>{
      'applied': true,
      'document_id': documentId,
      'document_uid': documentUid,
      'line_count': lineCount,
      'status': 'draft',
    };
  }

  double _positiveNumber(Object? value, String label) {
    if (value is! num || !value.isFinite || value <= 0) {
      throw FormatException('Invalid $label');
    }
    return value.toDouble();
  }

  int _nonNegativeInteger(Object? value, String label) {
    if (value is! num || value < 0 || value != value.roundToDouble()) {
      throw FormatException('Invalid $label');
    }
    return value.toInt();
  }
}
).hasMatch(allocationUid) ||
              !RegExp(r'^[a-f0-9]{32}
    required DatabaseExecutor transaction,
    required SyncTransactionEnvelope envelope,
    required Map<String, Object?> payload,
  }) async {
    final documentUid = payload['document_uid']?.toString() ?? '';
    final documentNo = payload['document_no']?.toString().trim() ?? '';
    final kind = payload['kind']?.toString() ?? '';
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(documentUid) ||
        documentNo.isEmpty ||
        documentNo.length > 120 ||
        !{'receipt','issue','transfer','return_in','return_out','adjustment'}.contains(kind) ||
        payload['status'] != 'draft') {
      throw const FormatException('Invalid portable document draft');
    }

    final identities = const SyncEntityIdentityStore();
    final existingDocumentId = await identities.findLocalId(
      database: transaction,
      entityType: 'document',
      syncUid: documentUid,
    );
    if (existingDocumentId != null) {
      return <String, Object?>{
        'applied': false,
        'reason': 'Document identity already exists without a matching accepted transaction',
      };
    }

    final createdByUsername = payload['created_by_username']?.toString() ?? '';
    final users = await transaction.query(
      'users',
      columns: ['id'],
      where: 'username=? AND is_active=1',
      whereArgs: [createdByUsername],
      limit: 1,
    );
    if (users.isEmpty) {
      return <String, Object?>{
        'applied': false,
        'reason': 'Document creator is not available on the receiving device',
      };
    }

    final partyType = payload['party_type']?.toString();
    final partyUid = payload['party_sync_uid']?.toString();
    int? partyId;
    if (partyType != null || partyUid != null) {
      if (!{'customer','supplier'}.contains(partyType) ||
          partyUid == null || partyUid.isEmpty) {
        throw const FormatException('Unsupported or incomplete document party reference');
      }
      final partyTable = partyType == 'customer' ? 'customers' : 'suppliers';
      final parties = await transaction.query(
        partyTable,
        columns: ['id'],
        where: 'sync_uid=?',
        whereArgs: [partyUid],
        limit: 1,
      );
      if (parties.isEmpty) {
        return <String, Object?>{
          'applied': false,
          'reason': 'Referenced $partyType is not available on the receiving device',
        };
      }
      partyId = parties.single['id'] as int;
    }

    int? referenceDocumentId;
    final referenceDocumentUid = payload['reference_document_uid']?.toString();
    if (referenceDocumentUid != null && referenceDocumentUid.isNotEmpty) {
      final localId = await identities.findLocalId(
        database: transaction,
        entityType: 'document',
        syncUid: referenceDocumentUid,
      );
      if (localId == null) {
        return <String, Object?>{
          'applied': false,
          'reason': 'Referenced original document has not arrived yet',
        };
      }
      referenceDocumentId = int.tryParse(localId);
      if (referenceDocumentId == null) {
        throw StateError('Referenced document identity has an invalid local key');
      }
    }

    int? stockLocationId;
    final locationCode = payload['stock_location_code']?.toString();
    if (locationCode != null && locationCode.isNotEmpty) {
      final locations = await transaction.query(
        'stock_locations',
        columns: ['id'],
        where: 'code=? AND is_active=1',
        whereArgs: [locationCode],
        limit: 1,
      );
      if (locations.isEmpty) {
        return <String, Object?>{
          'applied': false,
          'reason': 'Stock location $locationCode is not available on the receiving device',
        };
      }
      stockLocationId = locations.single['id'] as int;
    }

    final rawLines = payload['lines'];
    if (rawLines is! List || rawLines.isEmpty) {
      throw const FormatException('Document draft must contain at least one line');
    }
    final rawMovements = payload['stock_movements'];
    if (rawMovements is! List || rawMovements.isNotEmpty) {
      throw const FormatException('A draft document cannot contain posted stock movements');
    }

    final now = payload['created_at']?.toString() ??
        envelope.createdAt.toUtc().toIso8601String();
    final documentId = await transaction.insert('documents', {
      'document_no': documentNo,
      'kind': kind,
      'document_type': payload['document_type']?.toString() ?? 'standard',
      'status': 'draft',
      'party_type': partyType,
      'party_id': partyId,
      'party_name_snapshot': payload['party_name_snapshot'],
      'notes': payload['notes'],
      'reference_document_id': referenceDocumentId,
      'stock_location_id': stockLocationId,
      'created_by': users.single['id'],
      'created_at': now,
      'submitted_at': null,
      'approved_by': null,
      'approved_at': null,
      'rejection_reason': null,
      'delivery_status': payload['delivery_status']?.toString() ?? 'not_ready',
      'delivered_by': null,
      'delivered_at': null,
      'recipient_name': null,
      'recipient_signature_note': null,
    });
    await identities.ensureLocalIdentity(
      transaction: transaction,
      entityType: 'document',
      originDeviceId: envelope.originDeviceId,
      localId: documentId.toString(),
      syncUid: documentUid,
      createdAt: envelope.createdAt,
    );

    var lineCount = 0;
    for (final rawLine in rawLines) {
      if (rawLine is! Map) {
        throw const FormatException('Invalid document line snapshot');
      }
      final line = Map<String, Object?>.from(rawLine);
      final lineUid = line['line_uid']?.toString() ?? '';
      final productUid = line['product_sync_uid']?.toString() ?? '';
      final unitUid = line['product_unit_sync_uid']?.toString() ?? '';
      if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(lineUid) ||
          !RegExp(r'^[a-f0-9]{32}$').hasMatch(productUid) ||
          !RegExp(r'^[a-f0-9]{32}$').hasMatch(unitUid)) {
        throw const FormatException('Document line is missing a stable identity');
      }
      final products = await transaction.query(
        'products',
        columns: ['id'],
        where: 'sync_uid=? AND is_active=1',
        whereArgs: [productUid],
        limit: 1,
      );
      if (products.isEmpty) {
        throw StateError('A referenced product has not arrived on the receiving device');
      }
      final productId = products.single['id'] as int;
      final units = await transaction.query(
        'product_units',
        columns: ['id'],
        where: 'sync_uid=? AND product_id=? AND is_active=1',
        whereArgs: [unitUid, productId],
        limit: 1,
      );
      if (units.isEmpty) {
        throw StateError('A referenced product unit has not arrived on the receiving device');
      }

      int? sourceLineId;
      final sourceLineUid = line['reference_document_line_uid']?.toString();
      if (sourceLineUid != null && sourceLineUid.isNotEmpty) {
        final sourceLocalId = await identities.findLocalId(
          database: transaction,
          entityType: 'document_line',
          syncUid: sourceLineUid,
        );
        if (sourceLocalId == null) {
          throw StateError('Referenced original document line has not arrived yet');
        }
        sourceLineId = int.tryParse(sourceLocalId);
        if (sourceLineId == null) {
          throw StateError('Referenced document line identity has an invalid local key');
        }
      }

      final enteredQuantity = _positiveNumber(line['entered_quantity'], 'entered quantity');
      final factor = _positiveNumber(line['factor_to_base_snapshot'], 'unit conversion');
      final baseQuantity = _positiveNumber(line['base_quantity'], 'base quantity');
      final lineId = await transaction.insert('document_lines', {
        'document_id': documentId,
        'product_id': productId,
        'product_name_snapshot': line['product_name_snapshot']?.toString() ?? '',
        'unit_name_snapshot': line['unit_name_snapshot']?.toString() ?? '',
        'entered_quantity': enteredQuantity,
        'factor_to_base_snapshot': factor,
        'base_quantity': baseQuantity,
        'unit_price_minor': _nonNegativeInteger(line['unit_price_minor'], 'unit price'),
        'packaging_note': line['packaging_note'],
        'created_at': line['created_at']?.toString() ?? now,
        'reference_document_line_id': sourceLineId,
      });
      await identities.ensureLocalIdentity(
        transaction: transaction,
        entityType: 'document_line',
        originDeviceId: envelope.originDeviceId,
        localId: lineId.toString(),
        syncUid: lineUid,
        createdAt: envelope.createdAt,
      );
      lineCount++;

      final rawSplits = line['expiry_splits'];
      if (rawSplits is! List) {
        throw const FormatException('Invalid expiry split collection');
      }
      var splitTotal = 0.0;
      for (final rawSplit in rawSplits) {
        if (rawSplit is! Map) {
          throw const FormatException('Invalid expiry split snapshot');
        }
        final split = Map<String, Object?>.from(rawSplit);
        final splitUid = split['split_uid']?.toString() ?? '';
        if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(splitUid)) {
          throw const FormatException('Expiry split is missing a stable identity');
        }
        final splitQty = _positiveNumber(split['quantity_base'], 'expiry split quantity');
        splitTotal += splitQty;
        final splitId = await transaction.insert('document_line_expiry_splits', {
          'document_line_id': lineId,
          'expiry_date': split['expiry_date'],
          'entered_quantity': _positiveNumber(split['entered_quantity'], 'expiry split entered quantity'),
          'unit_name_snapshot': split['unit_name_snapshot']?.toString() ?? '',
          'factor_to_base_snapshot': _positiveNumber(split['factor_to_base_snapshot'], 'expiry split unit conversion'),
          'quantity_base': splitQty,
          'created_at': split['created_at']?.toString() ?? now,
        });
        await identities.ensureLocalIdentity(
          transaction: transaction,
          entityType: 'document_line_expiry_split',
          originDeviceId: envelope.originDeviceId,
          localId: splitId.toString(),
          syncUid: splitUid,
          createdAt: envelope.createdAt,
        );
      }
      if (rawSplits.isNotEmpty && (splitTotal - baseQuantity).abs() > 0.000001) {
        throw StateError('Expiry split quantities do not equal their document line quantity');
      }
    }

    return <String, Object?>{
      'applied': true,
      'document_id': documentId,
      'document_uid': documentUid,
      'line_count': lineCount,
      'status': 'draft',
    };
  }

  double _positiveNumber(Object? value, String label) {
    if (value is! num || !value.isFinite || value <= 0) {
      throw FormatException('Invalid $label');
    }
    return value.toDouble();
  }

  int _nonNegativeInteger(Object? value, String label) {
    if (value is! num || value < 0 || value != value.roundToDouble()) {
      throw FormatException('Invalid $label');
    }
    return value.toInt();
  }
}
).hasMatch(batchUid)) {
            throw const FormatException('FIFO allocation is missing a stable identity');
          }
          final batchLocalId = await identities.findLocalId(
            database: transaction, entityType: 'stock_batch', syncUid: batchUid,
          );
          int batchId;
          if (batchLocalId == null) {
            if (kind != 'receipt' ||
                allocation['receipt_document_uid'] != uid) {
              throw StateError('FIFO batch dependency has not arrived on this device');
            }
            final batchProductUid = allocation['batch_product_sync_uid']?.toString() ?? '';
            if (batchProductUid != productUid) {
              throw StateError('Receipt batch product does not match its movement');
            }
            final receiptLineUid = allocation['receipt_document_line_uid']?.toString() ?? '';
            final receiptLineId = await identities.findLocalId(
              database: transaction, entityType: 'document_line',
              syncUid: receiptLineUid,
            );
            if (receiptLineId == null) throw StateError('Receipt batch line is unavailable');
            final batchProductRows = await transaction.query(
              'products', columns: ['id'], where: 'sync_uid=?',
              whereArgs: [batchProductUid], limit: 1,
            );
            if (batchProductRows.isEmpty) throw StateError('Receipt batch product is unavailable');
            batchId = await transaction.insert('stock_batches', {
              'product_id': batchProductRows.single['id'],
              'receipt_document_id': documentId,
              'receipt_document_line_id': int.parse(receiptLineId),
              'expiry_date': allocation['batch_expiry_date'],
              'received_quantity_base': _positiveNumber(
                allocation['batch_received_quantity_base'], 'batch received quantity',
              ),
              'received_quantity': _positiveNumber(
                allocation['batch_received_quantity'], 'batch entered quantity',
              ),
              'unit_name_snapshot': allocation['batch_unit_name_snapshot']?.toString() ?? '',
              'factor_to_base_snapshot': _positiveNumber(
                allocation['batch_factor_to_base_snapshot'], 'batch unit factor',
              ),
              'created_at': allocation['batch_created_at']?.toString() ??
                  envelope.createdAt.toUtc().toIso8601String(),
            });
            await identities.ensureLocalIdentity(
              transaction: transaction, entityType: 'stock_batch',
              originDeviceId: envelope.originDeviceId, localId: batchId.toString(),
              syncUid: batchUid, createdAt: envelope.createdAt,
            );
          } else {
            final parsed = int.tryParse(batchLocalId);
            if (parsed == null) throw StateError('Invalid local FIFO batch identity');
            batchId = parsed;
          }
          final batchRows = await transaction.query(
            'stock_batches', where: 'id=?', whereArgs: [batchId], limit: 1,
          );
          if (batchRows.isEmpty || batchRows.single['product_id'] != line['product_id']) {
            throw StateError('FIFO batch does not belong to the movement product');
          }
          final allocationQuantity = _positiveNumber(
            allocation['quantity_base'], 'FIFO allocation quantity',
          );
          final enteredQuantity = _positiveNumber(
            allocation['entered_quantity'], 'FIFO entered quantity',
          );
          final factor = _positiveNumber(
            allocation['factor_to_base_snapshot'], 'FIFO allocation unit factor',
          );
          if ((enteredQuantity * factor - allocationQuantity).abs() > 0.000001) {
            throw StateError('FIFO allocation entered and base quantities disagree');
          }
          if (expectedDirection == 'OUT') {
            final availableRows = await transaction.rawQuery('''
              SELECT b.received_quantity_base-COALESCE((
                SELECT SUM(CASE
                  WHEN sm.direction='OUT' THEN a.quantity_base
                  WHEN sm.direction='IN' AND sd.kind IN ('return_in','adjustment')
                    THEN -a.quantity_base ELSE 0 END)
                FROM stock_movement_allocations a
                JOIN stock_movements sm ON sm.id=a.stock_movement_id
                JOIN documents sd ON sd.id=sm.document_id
                WHERE a.batch_id=b.id
              ),0) AS available_base
              FROM stock_batches b WHERE b.id=?
            ''', [batchId]);
            final available = availableRows.isEmpty
                ? 0.0 : (availableRows.single['available_base'] as num).toDouble();
            if (allocationQuantity > available + 0.000001) {
              throw StateError('FIFO allocation exceeds the locally available batch quantity');
            }
          }
          final allocationId = await transaction.insert('stock_movement_allocations', {
            'stock_movement_id': movementId,
            'batch_id': batchId,
            'quantity_base': allocationQuantity,
            'entered_quantity': enteredQuantity,
            'unit_name_snapshot': allocation['unit_name_snapshot']?.toString() ?? '',
            'factor_to_base_snapshot': factor,
          });
          await identities.ensureLocalIdentity(
            transaction: transaction, entityType: 'stock_movement_allocation',
            originDeviceId: envelope.originDeviceId, localId: allocationId.toString(),
            syncUid: allocationUid, createdAt: envelope.createdAt,
          );
          allocatedTotal += allocationQuantity;
        }
        if ((allocatedTotal - quantity).abs() > 0.000001) {
          throw StateError('FIFO allocations do not equal the stock movement quantity');
        }
      }
      if (seenLineUids.length != lines.length) {
        throw StateError('Approved document is missing one or more stock movements');
      }
      final approvedAt = payload['approved_at']?.toString() ?? '';
      if (approvedAt.isEmpty) throw const FormatException('Missing approval timestamp');
      await transaction.update('documents', {
        'status': 'approved',
        'approved_by': approverId,
        'approved_at': approvedAt,
        'delivery_status': payload['delivery_status']?.toString() ?? 'not_ready',
      }, where: 'id=?', whereArgs: [documentId]);
      await _applyApprovalHistorySnapshot(
        transaction: transaction, envelope: envelope,
        documentId: documentId, payload: payload,
      );
    } else {
      if (document['status'] != 'approved' ||
          document['delivery_status'] == 'delivered' ||
          payload['delivery_status'] != 'delivered') {
        throw StateError('Only an approved undelivered document can be delivered');
      }
      final deliveredBy = payload['delivered_by_username']?.toString() ?? '';
      final actors = await transaction.query(
        'users', columns: ['id'],
        where: 'username=? AND is_active=1', whereArgs: [deliveredBy], limit: 1,
      );
      final deliveredAt = payload['delivered_at']?.toString() ?? '';
      if (actors.isEmpty || deliveredAt.isEmpty) {
        return {'applied': false, 'reason': 'Delivery employee or timestamp is unavailable'};
      }
      await transaction.update('documents', {
        'delivery_status': 'delivered',
        'delivered_by': actors.single['id'],
        'delivered_at': deliveredAt,
        'recipient_name': payload['recipient_name']?.toString(),
        'recipient_signature_note': payload['recipient_signature_note']?.toString(),
      }, where: 'id=?', whereArgs: [documentId]);
    }
    return {
      'applied': true, 'document_uid': uid, 'document_id': documentId,
      'status': payload['status'] ?? payload['delivery_status'],
    };
  }

  Future<void> _applyApprovalHistorySnapshot({
    required DatabaseExecutor transaction,
    required SyncTransactionEnvelope envelope,
    required int documentId,
    required Map<String, Object?> payload,
  }) async {
    final history = payload['approval_history'];
    if (history is! List) throw const FormatException('Invalid approval history snapshot');
    const identities = SyncEntityIdentityStore();
    for (final raw in history) {
      if (raw is! Map) throw const FormatException('Invalid approval history entry');
      final item = Map<String, Object?>.from(raw);
      final uid = item['history_uid']?.toString() ?? '';
      final action = item['action']?.toString() ?? '';
      if (!RegExp(r'^[a-f0-9]{32}
    required DatabaseExecutor transaction,
    required SyncTransactionEnvelope envelope,
    required Map<String, Object?> payload,
  }) async {
    final documentUid = payload['document_uid']?.toString() ?? '';
    final documentNo = payload['document_no']?.toString().trim() ?? '';
    final kind = payload['kind']?.toString() ?? '';
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(documentUid) ||
        documentNo.isEmpty ||
        documentNo.length > 120 ||
        !{'receipt','issue','transfer','return_in','return_out','adjustment'}.contains(kind) ||
        payload['status'] != 'draft') {
      throw const FormatException('Invalid portable document draft');
    }

    final identities = const SyncEntityIdentityStore();
    final existingDocumentId = await identities.findLocalId(
      database: transaction,
      entityType: 'document',
      syncUid: documentUid,
    );
    if (existingDocumentId != null) {
      return <String, Object?>{
        'applied': false,
        'reason': 'Document identity already exists without a matching accepted transaction',
      };
    }

    final createdByUsername = payload['created_by_username']?.toString() ?? '';
    final users = await transaction.query(
      'users',
      columns: ['id'],
      where: 'username=? AND is_active=1',
      whereArgs: [createdByUsername],
      limit: 1,
    );
    if (users.isEmpty) {
      return <String, Object?>{
        'applied': false,
        'reason': 'Document creator is not available on the receiving device',
      };
    }

    final partyType = payload['party_type']?.toString();
    final partyUid = payload['party_sync_uid']?.toString();
    int? partyId;
    if (partyType != null || partyUid != null) {
      if (!{'customer','supplier'}.contains(partyType) ||
          partyUid == null || partyUid.isEmpty) {
        throw const FormatException('Unsupported or incomplete document party reference');
      }
      final partyTable = partyType == 'customer' ? 'customers' : 'suppliers';
      final parties = await transaction.query(
        partyTable,
        columns: ['id'],
        where: 'sync_uid=?',
        whereArgs: [partyUid],
        limit: 1,
      );
      if (parties.isEmpty) {
        return <String, Object?>{
          'applied': false,
          'reason': 'Referenced $partyType is not available on the receiving device',
        };
      }
      partyId = parties.single['id'] as int;
    }

    int? referenceDocumentId;
    final referenceDocumentUid = payload['reference_document_uid']?.toString();
    if (referenceDocumentUid != null && referenceDocumentUid.isNotEmpty) {
      final localId = await identities.findLocalId(
        database: transaction,
        entityType: 'document',
        syncUid: referenceDocumentUid,
      );
      if (localId == null) {
        return <String, Object?>{
          'applied': false,
          'reason': 'Referenced original document has not arrived yet',
        };
      }
      referenceDocumentId = int.tryParse(localId);
      if (referenceDocumentId == null) {
        throw StateError('Referenced document identity has an invalid local key');
      }
    }

    int? stockLocationId;
    final locationCode = payload['stock_location_code']?.toString();
    if (locationCode != null && locationCode.isNotEmpty) {
      final locations = await transaction.query(
        'stock_locations',
        columns: ['id'],
        where: 'code=? AND is_active=1',
        whereArgs: [locationCode],
        limit: 1,
      );
      if (locations.isEmpty) {
        return <String, Object?>{
          'applied': false,
          'reason': 'Stock location $locationCode is not available on the receiving device',
        };
      }
      stockLocationId = locations.single['id'] as int;
    }

    final rawLines = payload['lines'];
    if (rawLines is! List || rawLines.isEmpty) {
      throw const FormatException('Document draft must contain at least one line');
    }
    final rawMovements = payload['stock_movements'];
    if (rawMovements is! List || rawMovements.isNotEmpty) {
      throw const FormatException('A draft document cannot contain posted stock movements');
    }

    final now = payload['created_at']?.toString() ??
        envelope.createdAt.toUtc().toIso8601String();
    final documentId = await transaction.insert('documents', {
      'document_no': documentNo,
      'kind': kind,
      'document_type': payload['document_type']?.toString() ?? 'standard',
      'status': 'draft',
      'party_type': partyType,
      'party_id': partyId,
      'party_name_snapshot': payload['party_name_snapshot'],
      'notes': payload['notes'],
      'reference_document_id': referenceDocumentId,
      'stock_location_id': stockLocationId,
      'created_by': users.single['id'],
      'created_at': now,
      'submitted_at': null,
      'approved_by': null,
      'approved_at': null,
      'rejection_reason': null,
      'delivery_status': payload['delivery_status']?.toString() ?? 'not_ready',
      'delivered_by': null,
      'delivered_at': null,
      'recipient_name': null,
      'recipient_signature_note': null,
    });
    await identities.ensureLocalIdentity(
      transaction: transaction,
      entityType: 'document',
      originDeviceId: envelope.originDeviceId,
      localId: documentId.toString(),
      syncUid: documentUid,
      createdAt: envelope.createdAt,
    );

    var lineCount = 0;
    for (final rawLine in rawLines) {
      if (rawLine is! Map) {
        throw const FormatException('Invalid document line snapshot');
      }
      final line = Map<String, Object?>.from(rawLine);
      final lineUid = line['line_uid']?.toString() ?? '';
      final productUid = line['product_sync_uid']?.toString() ?? '';
      final unitUid = line['product_unit_sync_uid']?.toString() ?? '';
      if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(lineUid) ||
          !RegExp(r'^[a-f0-9]{32}$').hasMatch(productUid) ||
          !RegExp(r'^[a-f0-9]{32}$').hasMatch(unitUid)) {
        throw const FormatException('Document line is missing a stable identity');
      }
      final products = await transaction.query(
        'products',
        columns: ['id'],
        where: 'sync_uid=? AND is_active=1',
        whereArgs: [productUid],
        limit: 1,
      );
      if (products.isEmpty) {
        throw StateError('A referenced product has not arrived on the receiving device');
      }
      final productId = products.single['id'] as int;
      final units = await transaction.query(
        'product_units',
        columns: ['id'],
        where: 'sync_uid=? AND product_id=? AND is_active=1',
        whereArgs: [unitUid, productId],
        limit: 1,
      );
      if (units.isEmpty) {
        throw StateError('A referenced product unit has not arrived on the receiving device');
      }

      int? sourceLineId;
      final sourceLineUid = line['reference_document_line_uid']?.toString();
      if (sourceLineUid != null && sourceLineUid.isNotEmpty) {
        final sourceLocalId = await identities.findLocalId(
          database: transaction,
          entityType: 'document_line',
          syncUid: sourceLineUid,
        );
        if (sourceLocalId == null) {
          throw StateError('Referenced original document line has not arrived yet');
        }
        sourceLineId = int.tryParse(sourceLocalId);
        if (sourceLineId == null) {
          throw StateError('Referenced document line identity has an invalid local key');
        }
      }

      final enteredQuantity = _positiveNumber(line['entered_quantity'], 'entered quantity');
      final factor = _positiveNumber(line['factor_to_base_snapshot'], 'unit conversion');
      final baseQuantity = _positiveNumber(line['base_quantity'], 'base quantity');
      final lineId = await transaction.insert('document_lines', {
        'document_id': documentId,
        'product_id': productId,
        'product_name_snapshot': line['product_name_snapshot']?.toString() ?? '',
        'unit_name_snapshot': line['unit_name_snapshot']?.toString() ?? '',
        'entered_quantity': enteredQuantity,
        'factor_to_base_snapshot': factor,
        'base_quantity': baseQuantity,
        'unit_price_minor': _nonNegativeInteger(line['unit_price_minor'], 'unit price'),
        'packaging_note': line['packaging_note'],
        'created_at': line['created_at']?.toString() ?? now,
        'reference_document_line_id': sourceLineId,
      });
      await identities.ensureLocalIdentity(
        transaction: transaction,
        entityType: 'document_line',
        originDeviceId: envelope.originDeviceId,
        localId: lineId.toString(),
        syncUid: lineUid,
        createdAt: envelope.createdAt,
      );
      lineCount++;

      final rawSplits = line['expiry_splits'];
      if (rawSplits is! List) {
        throw const FormatException('Invalid expiry split collection');
      }
      var splitTotal = 0.0;
      for (final rawSplit in rawSplits) {
        if (rawSplit is! Map) {
          throw const FormatException('Invalid expiry split snapshot');
        }
        final split = Map<String, Object?>.from(rawSplit);
        final splitUid = split['split_uid']?.toString() ?? '';
        if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(splitUid)) {
          throw const FormatException('Expiry split is missing a stable identity');
        }
        final splitQty = _positiveNumber(split['quantity_base'], 'expiry split quantity');
        splitTotal += splitQty;
        final splitId = await transaction.insert('document_line_expiry_splits', {
          'document_line_id': lineId,
          'expiry_date': split['expiry_date'],
          'entered_quantity': _positiveNumber(split['entered_quantity'], 'expiry split entered quantity'),
          'unit_name_snapshot': split['unit_name_snapshot']?.toString() ?? '',
          'factor_to_base_snapshot': _positiveNumber(split['factor_to_base_snapshot'], 'expiry split unit conversion'),
          'quantity_base': splitQty,
          'created_at': split['created_at']?.toString() ?? now,
        });
        await identities.ensureLocalIdentity(
          transaction: transaction,
          entityType: 'document_line_expiry_split',
          originDeviceId: envelope.originDeviceId,
          localId: splitId.toString(),
          syncUid: splitUid,
          createdAt: envelope.createdAt,
        );
      }
      if (rawSplits.isNotEmpty && (splitTotal - baseQuantity).abs() > 0.000001) {
        throw StateError('Expiry split quantities do not equal their document line quantity');
      }
    }

    return <String, Object?>{
      'applied': true,
      'document_id': documentId,
      'document_uid': documentUid,
      'line_count': lineCount,
      'status': 'draft',
    };
  }

  double _positiveNumber(Object? value, String label) {
    if (value is! num || !value.isFinite || value <= 0) {
      throw FormatException('Invalid $label');
    }
    return value.toDouble();
  }

  int _nonNegativeInteger(Object? value, String label) {
    if (value is! num || value < 0 || value != value.roundToDouble()) {
      throw FormatException('Invalid $label');
    }
    return value.toInt();
  }
}
).hasMatch(uid) ||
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
        'document_id': documentId,
        'action': action,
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

  Future<Map<String, Object?>> _applyDocumentDraft({
    required DatabaseExecutor transaction,
    required SyncTransactionEnvelope envelope,
    required Map<String, Object?> payload,
  }) async {
    final documentUid = payload['document_uid']?.toString() ?? '';
    final documentNo = payload['document_no']?.toString().trim() ?? '';
    final kind = payload['kind']?.toString() ?? '';
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(documentUid) ||
        documentNo.isEmpty ||
        documentNo.length > 120 ||
        !{'receipt','issue','transfer','return_in','return_out','adjustment'}.contains(kind) ||
        payload['status'] != 'draft') {
      throw const FormatException('Invalid portable document draft');
    }

    final identities = const SyncEntityIdentityStore();
    final existingDocumentId = await identities.findLocalId(
      database: transaction,
      entityType: 'document',
      syncUid: documentUid,
    );
    if (existingDocumentId != null) {
      return <String, Object?>{
        'applied': false,
        'reason': 'Document identity already exists without a matching accepted transaction',
      };
    }

    final createdByUsername = payload['created_by_username']?.toString() ?? '';
    final users = await transaction.query(
      'users',
      columns: ['id'],
      where: 'username=? AND is_active=1',
      whereArgs: [createdByUsername],
      limit: 1,
    );
    if (users.isEmpty) {
      return <String, Object?>{
        'applied': false,
        'reason': 'Document creator is not available on the receiving device',
      };
    }

    final partyType = payload['party_type']?.toString();
    final partyUid = payload['party_sync_uid']?.toString();
    int? partyId;
    if (partyType != null || partyUid != null) {
      if (!{'customer','supplier'}.contains(partyType) ||
          partyUid == null || partyUid.isEmpty) {
        throw const FormatException('Unsupported or incomplete document party reference');
      }
      final partyTable = partyType == 'customer' ? 'customers' : 'suppliers';
      final parties = await transaction.query(
        partyTable,
        columns: ['id'],
        where: 'sync_uid=?',
        whereArgs: [partyUid],
        limit: 1,
      );
      if (parties.isEmpty) {
        return <String, Object?>{
          'applied': false,
          'reason': 'Referenced $partyType is not available on the receiving device',
        };
      }
      partyId = parties.single['id'] as int;
    }

    int? referenceDocumentId;
    final referenceDocumentUid = payload['reference_document_uid']?.toString();
    if (referenceDocumentUid != null && referenceDocumentUid.isNotEmpty) {
      final localId = await identities.findLocalId(
        database: transaction,
        entityType: 'document',
        syncUid: referenceDocumentUid,
      );
      if (localId == null) {
        return <String, Object?>{
          'applied': false,
          'reason': 'Referenced original document has not arrived yet',
        };
      }
      referenceDocumentId = int.tryParse(localId);
      if (referenceDocumentId == null) {
        throw StateError('Referenced document identity has an invalid local key');
      }
    }

    int? stockLocationId;
    final locationCode = payload['stock_location_code']?.toString();
    if (locationCode != null && locationCode.isNotEmpty) {
      final locations = await transaction.query(
        'stock_locations',
        columns: ['id'],
        where: 'code=? AND is_active=1',
        whereArgs: [locationCode],
        limit: 1,
      );
      if (locations.isEmpty) {
        return <String, Object?>{
          'applied': false,
          'reason': 'Stock location $locationCode is not available on the receiving device',
        };
      }
      stockLocationId = locations.single['id'] as int;
    }

    final rawLines = payload['lines'];
    if (rawLines is! List || rawLines.isEmpty) {
      throw const FormatException('Document draft must contain at least one line');
    }
    final rawMovements = payload['stock_movements'];
    if (rawMovements is! List || rawMovements.isNotEmpty) {
      throw const FormatException('A draft document cannot contain posted stock movements');
    }

    final now = payload['created_at']?.toString() ??
        envelope.createdAt.toUtc().toIso8601String();
    final documentId = await transaction.insert('documents', {
      'document_no': documentNo,
      'kind': kind,
      'document_type': payload['document_type']?.toString() ?? 'standard',
      'status': 'draft',
      'party_type': partyType,
      'party_id': partyId,
      'party_name_snapshot': payload['party_name_snapshot'],
      'notes': payload['notes'],
      'reference_document_id': referenceDocumentId,
      'stock_location_id': stockLocationId,
      'created_by': users.single['id'],
      'created_at': now,
      'submitted_at': null,
      'approved_by': null,
      'approved_at': null,
      'rejection_reason': null,
      'delivery_status': payload['delivery_status']?.toString() ?? 'not_ready',
      'delivered_by': null,
      'delivered_at': null,
      'recipient_name': null,
      'recipient_signature_note': null,
    });
    await identities.ensureLocalIdentity(
      transaction: transaction,
      entityType: 'document',
      originDeviceId: envelope.originDeviceId,
      localId: documentId.toString(),
      syncUid: documentUid,
      createdAt: envelope.createdAt,
    );

    var lineCount = 0;
    for (final rawLine in rawLines) {
      if (rawLine is! Map) {
        throw const FormatException('Invalid document line snapshot');
      }
      final line = Map<String, Object?>.from(rawLine);
      final lineUid = line['line_uid']?.toString() ?? '';
      final productUid = line['product_sync_uid']?.toString() ?? '';
      final unitUid = line['product_unit_sync_uid']?.toString() ?? '';
      if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(lineUid) ||
          !RegExp(r'^[a-f0-9]{32}$').hasMatch(productUid) ||
          !RegExp(r'^[a-f0-9]{32}$').hasMatch(unitUid)) {
        throw const FormatException('Document line is missing a stable identity');
      }
      final products = await transaction.query(
        'products',
        columns: ['id'],
        where: 'sync_uid=? AND is_active=1',
        whereArgs: [productUid],
        limit: 1,
      );
      if (products.isEmpty) {
        throw StateError('A referenced product has not arrived on the receiving device');
      }
      final productId = products.single['id'] as int;
      final units = await transaction.query(
        'product_units',
        columns: ['id'],
        where: 'sync_uid=? AND product_id=? AND is_active=1',
        whereArgs: [unitUid, productId],
        limit: 1,
      );
      if (units.isEmpty) {
        throw StateError('A referenced product unit has not arrived on the receiving device');
      }

      int? sourceLineId;
      final sourceLineUid = line['reference_document_line_uid']?.toString();
      if (sourceLineUid != null && sourceLineUid.isNotEmpty) {
        final sourceLocalId = await identities.findLocalId(
          database: transaction,
          entityType: 'document_line',
          syncUid: sourceLineUid,
        );
        if (sourceLocalId == null) {
          throw StateError('Referenced original document line has not arrived yet');
        }
        sourceLineId = int.tryParse(sourceLocalId);
        if (sourceLineId == null) {
          throw StateError('Referenced document line identity has an invalid local key');
        }
      }

      final enteredQuantity = _positiveNumber(line['entered_quantity'], 'entered quantity');
      final factor = _positiveNumber(line['factor_to_base_snapshot'], 'unit conversion');
      final baseQuantity = _positiveNumber(line['base_quantity'], 'base quantity');
      final lineId = await transaction.insert('document_lines', {
        'document_id': documentId,
        'product_id': productId,
        'product_name_snapshot': line['product_name_snapshot']?.toString() ?? '',
        'unit_name_snapshot': line['unit_name_snapshot']?.toString() ?? '',
        'entered_quantity': enteredQuantity,
        'factor_to_base_snapshot': factor,
        'base_quantity': baseQuantity,
        'unit_price_minor': _nonNegativeInteger(line['unit_price_minor'], 'unit price'),
        'packaging_note': line['packaging_note'],
        'created_at': line['created_at']?.toString() ?? now,
        'reference_document_line_id': sourceLineId,
      });
      await identities.ensureLocalIdentity(
        transaction: transaction,
        entityType: 'document_line',
        originDeviceId: envelope.originDeviceId,
        localId: lineId.toString(),
        syncUid: lineUid,
        createdAt: envelope.createdAt,
      );
      lineCount++;

      final rawSplits = line['expiry_splits'];
      if (rawSplits is! List) {
        throw const FormatException('Invalid expiry split collection');
      }
      var splitTotal = 0.0;
      for (final rawSplit in rawSplits) {
        if (rawSplit is! Map) {
          throw const FormatException('Invalid expiry split snapshot');
        }
        final split = Map<String, Object?>.from(rawSplit);
        final splitUid = split['split_uid']?.toString() ?? '';
        if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(splitUid)) {
          throw const FormatException('Expiry split is missing a stable identity');
        }
        final splitQty = _positiveNumber(split['quantity_base'], 'expiry split quantity');
        splitTotal += splitQty;
        final splitId = await transaction.insert('document_line_expiry_splits', {
          'document_line_id': lineId,
          'expiry_date': split['expiry_date'],
          'entered_quantity': _positiveNumber(split['entered_quantity'], 'expiry split entered quantity'),
          'unit_name_snapshot': split['unit_name_snapshot']?.toString() ?? '',
          'factor_to_base_snapshot': _positiveNumber(split['factor_to_base_snapshot'], 'expiry split unit conversion'),
          'quantity_base': splitQty,
          'created_at': split['created_at']?.toString() ?? now,
        });
        await identities.ensureLocalIdentity(
          transaction: transaction,
          entityType: 'document_line_expiry_split',
          originDeviceId: envelope.originDeviceId,
          localId: splitId.toString(),
          syncUid: splitUid,
          createdAt: envelope.createdAt,
        );
      }
      if (rawSplits.isNotEmpty && (splitTotal - baseQuantity).abs() > 0.000001) {
        throw StateError('Expiry split quantities do not equal their document line quantity');
      }
    }

    return <String, Object?>{
      'applied': true,
      'document_id': documentId,
      'document_uid': documentUid,
      'line_count': lineCount,
      'status': 'draft',
    };
  }

  double _positiveNumber(Object? value, String label) {
    if (value is! num || !value.isFinite || value <= 0) {
      throw FormatException('Invalid $label');
    }
    return value.toDouble();
  }

  int _nonNegativeInteger(Object? value, String label) {
    if (value is! num || value < 0 || value != value.roundToDouble()) {
      throw FormatException('Invalid $label');
    }
    return value.toInt();
  }
}
