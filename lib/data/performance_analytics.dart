import 'wms_database.dart';

/// Read-only financial aggregates derived from the existing approved WMS ledger.
/// This extension deliberately does not alter the SQLite schema.
extension WmsPerformanceAnalytics on WmsDatabase {
  Future<Map<String, int>> performanceSnapshot({
    required DateTime start,
    required DateTime end,
  }) async {
    final db = await database;
    final from = _dateOnly(start);
    final to = _dateOnly(end);

    Future<int> scalar(String sql, List<Object?> args) async {
      final rows = await db.rawQuery(sql, args);
      final value = rows.isEmpty ? 0 : rows.first.values.first;
      return (value as num?)?.round() ?? 0;
    }

    final sales = await scalar('''
      SELECT COALESCE(SUM(l.entered_quantity * l.unit_price_minor), 0) AS amount
      FROM documents d
      JOIN document_lines l ON l.document_id = d.id
      WHERE d.kind = 'issue' AND d.status = 'approved'
        AND date(COALESCE(d.approved_at, d.created_at)) BETWEEN date(?) AND date(?)
    ''', [from, to]);

    // Cost of goods sold is derived from the FIFO batch allocations already
    // recorded by the stock ledger. It is not the cash profit.
    final cogs = await scalar('''
      SELECT COALESCE(SUM(
        a.quantity_base *
        ((receipt_line.entered_quantity * receipt_line.unit_price_minor) /
          NULLIF(receipt_line.base_quantity, 0))
      ), 0) AS amount
      FROM stock_movement_allocations a
      JOIN stock_movements movement ON movement.id = a.stock_movement_id
      JOIN documents issue_doc ON issue_doc.id = movement.document_id
      JOIN stock_batches batch ON batch.id = a.batch_id
      JOIN document_lines receipt_line ON receipt_line.id = batch.receipt_document_line_id
      WHERE movement.direction = 'OUT'
        AND issue_doc.kind = 'issue' AND issue_doc.status = 'approved'
        AND date(COALESCE(issue_doc.approved_at, issue_doc.created_at)) BETWEEN date(?) AND date(?)
    ''', [from, to]);

    final revenue = sales; // No separate non-sales revenue journal exists yet.

    // Sum positive balances party-by-party. A customer credit must not offset
    // another customer's debt, and a supplier advance must not hide another payable.
    final receivables = await scalar('''
      SELECT COALESCE(SUM(CASE WHEN balance_minor > 0 THEN balance_minor ELSE 0 END),0) AS amount
      FROM (
        SELECT c.id,
          COALESCE((SELECT SUM(l.entered_quantity*l.unit_price_minor)
            FROM documents d JOIN document_lines l ON l.document_id=d.id
            WHERE d.kind='issue' AND d.status='approved'
              AND d.party_type='customer' AND d.party_id=c.id
              AND date(COALESCE(d.approved_at,d.created_at)) <= date(?)),0)
          - COALESCE((SELECT SUM(l.entered_quantity*l.unit_price_minor)
            FROM documents d JOIN document_lines l ON l.document_id=d.id
            WHERE d.kind='return_in' AND d.status='approved'
              AND d.party_type='customer' AND d.party_id=c.id
              AND date(COALESCE(d.approved_at,d.created_at)) <= date(?)),0)
          - COALESCE((SELECT SUM(amount_minor) FROM customer_payments
            WHERE customer_id=c.id AND date(payment_date) <= date(?)),0) AS balance_minor
        FROM customers c
      )
    ''', [to, to, to]);

    final payables = await scalar('''
      SELECT COALESCE(SUM(CASE WHEN balance_minor > 0 THEN balance_minor ELSE 0 END),0) AS amount
      FROM (
        SELECT s.id,
          COALESCE((SELECT SUM(l.entered_quantity*l.unit_price_minor)
            FROM documents d JOIN document_lines l ON l.document_id=d.id
            WHERE d.kind='receipt' AND d.status='approved'
              AND d.party_type='supplier' AND d.party_id=s.id
              AND date(COALESCE(d.approved_at,d.created_at)) <= date(?)),0)
          - COALESCE((SELECT SUM(l.entered_quantity*l.unit_price_minor)
            FROM documents d JOIN document_lines l ON l.document_id=d.id
            WHERE d.kind='return_out' AND d.status='approved'
              AND d.party_type='supplier' AND d.party_id=s.id
              AND date(COALESCE(d.approved_at,d.created_at)) <= date(?)),0)
          - COALESCE((SELECT SUM(amount_minor) FROM supplier_payments
            WHERE supplier_id=s.id AND date(payment_date) <= date(?)),0) AS balance_minor
        FROM suppliers s
      )
    ''', [to, to, to]);

    return {
      'sales_minor': sales,
      'revenue_minor': revenue,
      'cogs_minor': cogs,
      'gross_profit_minor': sales - cogs,
      'receivables_minor': receivables,
      'payables_minor': payables,
    };
  }

  String _dateOnly(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
}
