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
    if (partyType == null) {
      return const <String, Object?>{
        'status': 'received',
        'applied': false,
        'reason': 'No business applier is registered for this operation',
      };
    }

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
        'status': 'received',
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
      if (!RegExp(r'^\d{4}-\d{2}$').hasMatch(dueMonth)) {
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

    final result = <String, Object?>{
      'payment_table': paymentTable,
      'payment_id': paymentId,
      'party_type': partyType,
      'party_id': partyRows.single['id'],
      'amount_minor': amountMinor,
      'payment_method': method,
    };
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
}
).hasMatch(paymentUid)) {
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

    final result = <String, Object?>{
      'payment_table': paymentTable,
      'payment_id': paymentId,
      'party_type': partyType,
      'party_id': partyRows.single['id'],
      'amount_minor': amountMinor,
      'payment_method': method,
    };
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
}
