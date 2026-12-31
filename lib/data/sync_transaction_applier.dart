import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import 'sync_transaction_envelope.dart';
import 'sync_entity_identity_store.dart';
import 'sync_document_lifecycle_applier.dart';
import 'sync_document_approval_applier.dart';
import 'sync_document_cancellation_applier.dart';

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
    if (envelope.transactionType == 'cashbox.movement_recorded') {
      businessResult = await _applyCashboxMovement(transaction, envelope);
    } else if (envelope.transactionType == 'cashbox.opening_balance_set') {
      businessResult = await _applyCashboxOpeningBalance(transaction, envelope);
    } else if (partyType != null) {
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
        envelope.transactionType == 'document.delivered') {
      businessResult = await const SyncDocumentLifecycleApplier().apply(
        transaction: transaction,
        envelope: envelope,
      );
    } else if (envelope.transactionType == 'document.approved') {
      businessResult = await const SyncDocumentApprovalApplier().apply(
        transaction: transaction,
        envelope: envelope,
      );
    } else if (envelope.transactionType == 'document.reversal_created') {
      final reversalDraft = await _applyDocumentDraft(
        transaction: transaction,
        envelope: envelope,
        payload: payload,
      );
      businessResult = reversalDraft['applied'] == true
          ? await const SyncDocumentApprovalApplier().apply(
              transaction: transaction,
              envelope: envelope,
            )
          : reversalDraft;
    } else if (envelope.transactionType == 'document.cancelled') {
      businessResult = await const SyncDocumentCancellationApplier().apply(
        transaction: transaction,
        envelope: envelope,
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

  Future<Map<String, Object?>> _applyCashboxMovement(
    DatabaseExecutor transaction,
    SyncTransactionEnvelope envelope,
  ) async {
    final payload = envelope.payload;
    final uid = payload['movement_uid']?.toString() ?? '';
    final type = payload['transaction_type']?.toString() ?? '';
    final direction = payload['direction']?.toString() ?? '';
    final amount = payload['amount_minor'];
    final description = payload['description']?.toString().trim() ?? '';
    final username = payload['created_by_username']?.toString() ?? '';
    final createdAt = payload['created_at']?.toString() ?? '';
    if (uid.length != 32 || !RegExp(r'^[a-f0-9]{32}').hasMatch(uid) ||
        !{'other', 'operating_expense'}.contains(type) ||
        (type == 'other' && direction != 'IN') ||
        (type == 'operating_expense' && direction != 'OUT') ||
        amount is! num || amount <= 0 || amount != amount.roundToDouble() ||
        description.isEmpty || createdAt.isEmpty || DateTime.tryParse(createdAt) == null ||
        username.isEmpty || (envelope.actorId ?? '').toLowerCase() != username.toLowerCase()) {
      throw const FormatException('Invalid manual cashbox movement envelope');
    }
    final users = await transaction.query('users', columns: ['id'],
      where: 'username=? COLLATE NOCASE AND is_active=1',
      whereArgs: [username], limit: 1);
    if (users.isEmpty) return {'applied': false, 'reason': 'Cashbox movement actor is unavailable'};
    const identities = SyncEntityIdentityStore();
    final existingLocal = await identities.findLocalId(
      database: transaction, entityType: 'cashbox_transaction', syncUid: uid);
    if (existingLocal != null) {
      final existingId = int.tryParse(existingLocal);
      if (existingId == null) throw StateError('Invalid cashbox movement identity');
      final rows = await transaction.query('cashbox_transactions',
        where: 'id=?', whereArgs: [existingId], limit: 1);
      if (rows.isEmpty || rows.single['transaction_type'] != type ||
          rows.single['amount_minor'] != amount.toInt() ||
          rows.single['direction'] != direction ||
          rows.single['description'] != description ||
          rows.single['created_at'] != createdAt) {
        throw StateError('Cashbox movement identity is already bound to different content');
      }
      return {'applied': true, 'duplicate': true, 'movement_id': existingId};
    }
    final id = await transaction.insert('cashbox_transactions', {
      'transaction_type': type, 'amount_minor': amount.toInt(),
      'direction': direction, 'description': description,
      'created_by': users.single['id'], 'created_at': createdAt,
    });
    await identities.ensureLocalIdentity(transaction: transaction,
      entityType: 'cashbox_transaction', originDeviceId: envelope.originDeviceId,
      localId: id.toString(), syncUid: uid, createdAt: envelope.createdAt);
    return {'applied': true, 'movement_id': id, 'movement_uid': uid};
  }

  Future<Map<String, Object?>> _applyCashboxOpeningBalance(
    DatabaseExecutor transaction,
    SyncTransactionEnvelope envelope,
  ) async {
    final payload = envelope.payload;
    final amount = payload['amount_minor'];
    final username = payload['changed_by_username']?.toString() ?? '';
    final changedAt = payload['changed_at']?.toString() ?? '';
    if (amount is! num || amount < 0 || amount != amount.roundToDouble() ||
        username.isEmpty || changedAt.isEmpty || DateTime.tryParse(changedAt) == null ||
        (envelope.actorId ?? '').toLowerCase() != username.toLowerCase()) {
      throw const FormatException('Invalid cashbox opening balance envelope');
    }
    final users = await transaction.query('users', columns: ['id'],
      where: 'username=? COLLATE NOCASE AND is_active=1',
      whereArgs: [username], limit: 1);
    if (users.isEmpty) return {'applied': false, 'reason': 'Opening balance actor is unavailable'};
    await transaction.insert('app_settings', {
      'setting_key': 'cashbox_opening_balance_minor',
      'setting_value': amount.toInt().toString(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    return {'applied': true, 'amount_minor': amount.toInt()};
  }

  Future<Map<String, Object?>> _applyDocumentDraft({
    required DatabaseExecutor transaction,
    required SyncTransactionEnvelope envelope,
    required Map<String, Object?> payload,
  }) async {
    final documentUid = payload['document_uid']?.toString() ?? '';
    final documentNo = payload['document_no']?.toString().trim() ?? '';
    final kind = payload['kind']?.toString() ?? '';
    final isReversal = envelope.transactionType == 'document.reversal_created';
    if (documentUid.length != 32 ||
        !RegExp(r'^[a-f0-9]{32}').hasMatch(documentUid) ||
        documentNo.isEmpty ||
        documentNo.length > 120 ||
        !{'receipt', 'issue', 'transfer', 'return_in', 'return_out', 'adjustment'}.contains(kind) ||
        (isReversal
            ? (kind != 'adjustment' || payload['status'] != 'approved')
            : (envelope.transactionType != 'document.draft_created' || payload['status'] != 'draft'))) {
      throw const FormatException('Invalid portable document draft or stock reversal');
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
    if (partyType == 'warehouse' && (partyUid == null || partyUid.isEmpty)) {
      partyId = null;
    } else if (partyType != null || partyUid != null) {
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
    if (rawMovements is! List ||
        (!isReversal && rawMovements.isNotEmpty) ||
        (isReversal && rawMovements.isEmpty)) {
      throw const FormatException('Document movement collection does not match the operation');
    }

    final now = payload['created_at']?.toString() ??
        envelope.createdAt.toUtc().toIso8601String();
    final documentId = await transaction.insert('documents', {
      'document_no': documentNo,
      'kind': kind,
      'document_type': payload['document_type']?.toString() ?? 'standard',
      'status': isReversal ? 'pending_approval' : 'draft',
      'party_type': partyType,
      'party_id': partyId,
      'party_name_snapshot': payload['party_name_snapshot'],
      'notes': payload['notes'],
      'reference_document_id': referenceDocumentId,
      'stock_location_id': stockLocationId,
      'created_by': users.single['id'],
      'created_at': now,
      'submitted_at': isReversal ? payload['submitted_at']?.toString() : null,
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
).hasMatch(documentUid) ||
        documentNo.isEmpty ||
        documentNo.length > 120 ||
        !{'receipt','issue','transfer','return_in','return_out','adjustment'}.contains(kind) ||
        (isReversal
            ? (kind != 'adjustment' || payload['status'] != 'approved')
            : (envelope.transactionType != 'document.draft_created' || payload['status'] != 'draft'))) {
      throw const FormatException('Invalid portable document draft or stock reversal');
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
).hasMatch(documentUid) ||
        documentNo.isEmpty ||
        documentNo.length > 120 ||
        !{'receipt', 'issue', 'transfer', 'return_in', 'return_out', 'adjustment'}
            .contains(kind) ||
        (isReversal
            ? (kind != 'adjustment' || payload['status'] != 'approved')
            : (envelope.transactionType != 'document.draft_created' ||
                payload['status'] != 'draft'))) {
      throw const FormatException('Invalid portable document draft or stock reversal');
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
    if (rawMovements is! List ||
        (!isReversal && rawMovements.isNotEmpty) ||
        (isReversal && rawMovements.isEmpty)) {
      throw const FormatException('Document movement collection does not match the operation');
    }

    final now = payload['created_at']?.toString() ??
        envelope.createdAt.toUtc().toIso8601String();
    final documentId = await transaction.insert('documents', {
      'document_no': documentNo,
      'kind': kind,
      'document_type': payload['document_type']?.toString() ?? 'standard',
      'status': isReversal ? 'pending_approval' : 'draft',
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
).hasMatch(documentUid) ||
        documentNo.isEmpty ||
        documentNo.length > 120 ||
        !{'receipt','issue','transfer','return_in','return_out','adjustment'}.contains(kind) ||
        (isReversal
            ? (kind != 'adjustment' || payload['status'] != 'approved')
            : (envelope.transactionType != 'document.draft_created' || payload['status'] != 'draft'))) {
      throw const FormatException('Invalid portable document draft or stock reversal');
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
