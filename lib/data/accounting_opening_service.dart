import 'package:sqflite/sqflite.dart';

import 'wms_database.dart';

/// Posts opening balances to the general ledger exactly once.
/// Draft sessions remain outside the ledger until this method succeeds.
extension WmsAccountingOpeningApproval on WmsDatabase {
  Future<int> approveAccountingOpeningSession({
    required int sessionId,
    required int approverId,
  }) async {
    if (sessionId <= 0 || approverId <= 0) {
      throw ArgumentError('A valid session and approver are required');
    }

    final db = await database;
    return db.transaction<int>((txn) async {
      final sessions = await txn.query(
        'accounting_opening_sessions',
        where: 'id = ?',
        whereArgs: [sessionId],
        limit: 1,
      );
      if (sessions.isEmpty) throw StateError('Opening session not found');

      final session = sessions.first;
      if (session['status'] != 'draft' || session['journal_id'] != null) {
        throw StateError('Only an unposted draft opening session can be approved');
      }

      final currency = (session['currency_code'] as String? ?? '').trim();
      final entryDate = (session['effective_date'] as String? ?? '').trim();
      if (currency.isEmpty || entryDate.isEmpty) {
        throw StateError('Opening session currency and effective date are required');
      }

      final lines = await txn.query(
        'accounting_opening_lines',
        where: 'session_id = ?',
        whereArgs: [sessionId],
        orderBy: 'id',
      );
      if (lines.isEmpty) throw StateError('An empty opening session cannot be approved');

      var totalDebit = 0;
      var totalCredit = 0;
      final journalLines = <Map<String, Object?>>[];

      for (final line in lines) {
        final debit = (line['debit_minor'] as num).toInt();
        final credit = (line['credit_minor'] as num).toInt();
        if (debit < 0 || credit < 0 || (debit == 0) == (credit == 0)) {
          throw StateError('Each opening line must contain either debit or credit');
        }
        totalDebit += debit;
        totalCredit += credit;

        final code = line['account_code'] as String;
        final accounts = await txn.query(
          'accounting_accounts',
          where: 'account_code = ? AND is_active = 1',
          whereArgs: [code],
          limit: 1,
        );
        if (accounts.isEmpty) {
          throw StateError('Account $code does not exist or is inactive');
        }
        final children = await txn.query(
          'accounting_accounts',
          columns: ['account_code'],
          where: 'parent_code = ? AND is_active = 1',
          whereArgs: [code],
          limit: 1,
        );
        if (children.isNotEmpty) {
          throw StateError('Posting to a group account is not allowed: $code');
        }

        final partyType = line['party_type'] as String?;
        final partyId = (line['party_id'] as num?)?.toInt();
        if (partyType == null && partyId != null ||
            partyType != null && partyId == null) {
          throw StateError('Party type and party reference must be supplied together');
        }
        if (partyType != null) {
          final expectedAccount = partyType == 'customer' ? '1200' : '2100';
          if (code != expectedAccount) {
            throw StateError(
              'A $partyType opening balance must use account $expectedAccount',
            );
          }
          final table = partyType == 'customer' ? 'customers' : 'suppliers';
          final parties = await txn.query(
            table,
            columns: ['id'],
            where: 'id = ?',
            whereArgs: [partyId],
            limit: 1,
          );
          if (parties.isEmpty) {
            throw StateError('$partyType reference $partyId does not exist');
          }
        }

        journalLines.add({
          'account_code': code,
          'account_name_snapshot': accounts.first['name_ar'] as String,
          'party_type': partyType,
          'party_id': partyId,
          'debit_minor': debit,
          'credit_minor': credit,
          'description': line['description'] ?? line['asset_reference'],
        });
      }

      if (totalDebit != totalCredit) {
        throw StateError(
          'Opening balances are not balanced: debit=$totalDebit, credit=$totalCredit',
        );
      }
      if (totalDebit <= 0) {
        throw StateError('Opening session total must be greater than zero');
      }

      // Re-check the source before insertion; the unique source index is the
      // final database-level protection against duplicate posting.
      final existing = await txn.query(
        'accounting_journals',
        columns: ['id'],
        where: 'source_type = ? AND source_id = ?',
        whereArgs: ['opening_balance', sessionId],
        limit: 1,
      );
      if (existing.isNotEmpty) {
        throw StateError('This opening session has already been posted');
      }

      final now = DateTime.now().toIso8601String();
      final sessionNo = session['session_no'] as String;
      final journalId = await txn.insert('accounting_journals', {
        'journal_no': 'OB-$sessionNo',
        'entry_date': entryDate,
        'source_type': 'opening_balance',
        'source_id': sessionId,
        'description': 'Opening balances $sessionNo ($currency)',
        'status': 'draft',
        'created_by': approverId,
        'created_at': now,
      });

      for (final line in journalLines) {
        await txn.insert('accounting_journal_lines', {
          'journal_id': journalId,
          ...line,
        });
      }

      // The database trigger validates balance and locks the posted journal.
      await txn.update(
        'accounting_journals',
        {
          'status': 'posted',
          'approved_by': approverId,
          'posted_at': now,
        },
        where: 'id = ? AND status = ?',
        whereArgs: [journalId, 'draft'],
      );

      final changed = await txn.update(
        'accounting_opening_sessions',
        {
          'status': 'approved',
          'journal_id': journalId,
          'approved_by': approverId,
          'approved_at': now,
        },
        where: "id = ? AND status = 'draft' AND journal_id IS NULL",
        whereArgs: [sessionId],
      );
      if (changed != 1) {
        throw StateError('Opening session changed during approval');
      }

      return journalId;
    });
  }
}
