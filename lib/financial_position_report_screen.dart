import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import 'data/wms_database.dart';

/// Shows activity within a selected period alongside receivable/payable balances
/// accumulated through the period end. All values are read from approved WMS
/// documents and recorded payment ledgers; draft/cancelled documents are excluded.
class FinancialPositionReportScreen extends StatefulWidget {
  const FinancialPositionReportScreen({
    super.key,
    required this.language,
    required this.currencyCode,
  });

  final String language;
  final String currencyCode;

  @override
  State<FinancialPositionReportScreen> createState() =>
      _FinancialPositionReportScreenState();
}

class _FinancialPositionReportScreenState
    extends State<FinancialPositionReportScreen> {
  final WmsDatabase _database = WmsDatabase.instance;
  late DateTime _start;
  late DateTime _end;
  bool _loading = true;
  Map<String, int> _values = {};

  bool get _ar => widget.language == 'ar';
  String _tr(String ar, String en, String fr) =>
      _ar ? ar : (widget.language == 'fr' ? fr : en);

  String _date(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-'
      '${value.month.toString().padLeft(2, '0')}-'
      '${value.day.toString().padLeft(2, '0')}';

  String _money(int value) =>
      '${(value / 1000).toStringAsFixed(3)} ${widget.currencyCode}';

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _start = DateTime(now.year, now.month, 1);
    _end = DateTime(now.year, now.month + 1, 0);
    _refresh();
  }

  Future<int> _sum(
    Database db,
    String sql,
    List<Object?> args,
  ) async {
    final rows = await db.rawQuery(sql, args);
    return (rows.first.values.first as num?)?.round() ?? 0;
  }

  Future<void> _refresh() async {
    setState(() => _loading = true);
    try {
      final db = await _database.database;
      final from = _date(_start);
      final until = _date(_end);

      final sales = await _sum(db, """
        SELECT COALESCE(SUM(l.entered_quantity*l.unit_price_minor),0)
        FROM documents d JOIN document_lines l ON l.document_id=d.id
        WHERE d.kind='issue' AND d.document_type='sale' AND d.status='approved'
          AND substr(COALESCE(d.approved_at,d.created_at),1,10) BETWEEN ? AND ?
      """, [from, until]);

      final salesReturns = await _sum(db, """
        SELECT COALESCE(SUM(l.entered_quantity*l.unit_price_minor),0)
        FROM documents d JOIN document_lines l ON l.document_id=d.id
        WHERE d.kind='return_in' AND d.party_type='customer' AND d.status='approved'
          AND substr(COALESCE(d.approved_at,d.created_at),1,10) BETWEEN ? AND ?
      """, [from, until]);

      final purchases = await _sum(db, """
        SELECT COALESCE(SUM(l.entered_quantity*l.unit_price_minor),0)
        FROM documents d JOIN document_lines l ON l.document_id=d.id
        WHERE d.kind='receipt' AND d.status='approved'
          AND d.party_type='supplier'
          AND COALESCE(d.document_type,'standard')<>'opening_stock'
          AND substr(COALESCE(d.approved_at,d.created_at),1,10) BETWEEN ? AND ?
      """, [from, until]);

      final purchaseReturns = await _sum(db, """
        SELECT COALESCE(SUM(l.entered_quantity*l.unit_price_minor),0)
        FROM documents d JOIN document_lines l ON l.document_id=d.id
        WHERE d.kind='return_out' AND d.party_type='supplier' AND d.status='approved'
          AND substr(COALESCE(d.approved_at,d.created_at),1,10) BETWEEN ? AND ?
      """, [from, until]);

      final customerCollections = await _sum(db, """
        SELECT COALESCE(SUM(amount_minor),0) FROM customer_payments
        WHERE substr(payment_date,1,10) BETWEEN ? AND ?
      """, [from, until]);

      final supplierPayments = await _sum(db, """
        SELECT COALESCE(SUM(amount_minor),0) FROM supplier_payments
        WHERE substr(payment_date,1,10) BETWEEN ? AND ?
      """, [from, until]);

      // FIFO cost is read from the actual batch allocations. Customer returns
      // reverse the cost of the returned sale allocations.
      final soldCost = await _sum(db, """
        SELECT COALESCE(SUM(
          CASE WHEN m.direction='OUT' THEN 1 ELSE -1 END
          * a.quantity_base * receipt_line.unit_price_minor
          / NULLIF(receipt_line.factor_to_base_snapshot,0)
        ),0)
        FROM stock_movement_allocations a
        JOIN stock_movements m ON m.id=a.stock_movement_id
        JOIN documents d ON d.id=m.document_id
        JOIN stock_batches b ON b.id=a.batch_id
        JOIN document_lines receipt_line ON receipt_line.id=b.receipt_document_line_id
        WHERE (
          (d.kind='issue' AND d.document_type='sale' AND m.direction='OUT')
          OR (d.kind='return_in' AND d.party_type='customer' AND m.direction='IN')
        ) AND d.status='approved'
          AND substr(COALESCE(d.approved_at,d.created_at),1,10) BETWEEN ? AND ?
      """, [from, until]);

      final expenses = await _sum(db, """
        SELECT COALESCE(SUM(amount_minor),0) FROM cashbox_transactions
        WHERE direction='OUT'
          AND transaction_type IN ('operating_expense','salary_payment')
          AND substr(created_at,1,10) BETWEEN ? AND ?
      """, [from, until]);

      // Balances are cumulative through the selected end date, not merely
      // the movement during the selected period.
      final receivables = await _sum(db, """
        SELECT
          COALESCE((SELECT SUM(l.entered_quantity*l.unit_price_minor)
            FROM documents d JOIN document_lines l ON l.document_id=d.id
            WHERE d.kind='issue' AND d.party_type='customer' AND d.status='approved'
              AND substr(COALESCE(d.approved_at,d.created_at),1,10)<=?),0)
          - COALESCE((SELECT SUM(l.entered_quantity*l.unit_price_minor)
            FROM documents d JOIN document_lines l ON l.document_id=d.id
            WHERE d.kind='return_in' AND d.party_type='customer' AND d.status='approved'
              AND substr(COALESCE(d.approved_at,d.created_at),1,10)<=?),0)
          - COALESCE((SELECT SUM(amount_minor) FROM customer_payments
            WHERE substr(payment_date,1,10)<=?),0)
      """, [until, until, until]);

      final payables = await _sum(db, """
        SELECT
          COALESCE((SELECT SUM(l.entered_quantity*l.unit_price_minor)
            FROM documents d JOIN document_lines l ON l.document_id=d.id
            WHERE d.kind='receipt' AND d.party_type='supplier' AND d.status='approved'
              AND COALESCE(d.document_type,'standard')<>'opening_stock'
              AND substr(COALESCE(d.approved_at,d.created_at),1,10)<=?),0)
          - COALESCE((SELECT SUM(l.entered_quantity*l.unit_price_minor)
            FROM documents d JOIN document_lines l ON l.document_id=d.id
            WHERE d.kind='return_out' AND d.party_type='supplier' AND d.status='approved'
              AND substr(COALESCE(d.approved_at,d.created_at),1,10)<=?),0)
          - COALESCE((SELECT SUM(amount_minor) FROM supplier_payments
            WHERE substr(payment_date,1,10)<=?),0)
      """, [until, until, until]);

      final netSales = sales - salesReturns;
      final grossProfit = netSales - soldCost;
      final netProfit = grossProfit - expenses;

      if (!mounted) return;
      setState(() {
        _values = {
          'sales': sales,
          'sales_returns': salesReturns,
          'net_sales': netSales,
          'purchases': purchases,
          'purchase_returns': purchaseReturns,
          'net_purchases': purchases - purchaseReturns,
          'customer_collections': customerCollections,
          'supplier_payments': supplierPayments,
          'sold_cost': soldCost,
          'gross_profit': grossProfit,
          'expenses': expenses,
          'net_profit': netProfit,
          'receivables': receivables,
          'payables': payables,
          'net_position': receivables - payables,
        };
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error.toString())),
      );
    }
  }

  Future<void> _setPreset(String preset) async {
    final now = DateTime.now();
    setState(() {
      if (preset == 'day') {
        _start = DateTime(now.year, now.month, now.day);
        _end = _start;
      } else if (preset == 'month') {
        _start = DateTime(now.year, now.month, 1);
        _end = DateTime(now.year, now.month + 1, 0);
      } else if (preset == 'year') {
        _start = DateTime(now.year, 1, 1);
        _end = DateTime(now.year, 12, 31);
      }
    });
    await _refresh();
  }

  Future<void> _chooseDate({required bool start}) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: start ? _start : _end,
      firstDate: DateTime(2000),
      lastDate: DateTime.now(),
    );
    if (picked == null) return;
    setState(() {
      if (start) {
        _start = picked;
        if (_end.isBefore(_start)) _end = _start;
      } else {
        _end = picked;
        if (_start.isAfter(_end)) _start = _end;
      }
    });
    await _refresh();
  }

  Widget _metric(String label, String key, IconData icon,
      {Color? color}) {
    final value = _values[key] ?? 0;
    return Card(
      child: ListTile(
        leading: Icon(icon, color: color),
        title: Text(label),
        trailing: Text(
          _money(value),
          style: TextStyle(fontWeight: FontWeight.bold, color: color),
        ),
      ),
    );
  }

  Widget _section(String title, List<Widget> children) => Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 6),
              ...children,
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => Directionality(
        textDirection: _ar ? TextDirection.rtl : TextDirection.ltr,
        child: Scaffold(
          appBar: AppBar(
            title: Text(_tr('التقرير المالي الشامل', 'Financial summary',
                'Synthèse financière')),
            actions: [
              IconButton(
                onPressed: _loading ? null : _refresh,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          body: _loading
              ? const Center(child: CircularProgressIndicator())
              : RefreshIndicator(
                  onRefresh: _refresh,
                  child: ListView(
                    padding: const EdgeInsets.all(12),
                    children: [
                      _section(
                        _tr('الفترة المحددة', 'Selected period',
                            'Période sélectionnée'),
                        [
                          Wrap(spacing: 8, runSpacing: 8, children: [
                            ActionChip(
                              label: Text(_tr('اليوم', 'Day', 'Jour')),
                              onPressed: () => _setPreset('day'),
                            ),
                            ActionChip(
                              label: Text(_tr('هذا الشهر', 'This month', 'Ce mois')),
                              onPressed: () => _setPreset('month'),
                            ),
                            ActionChip(
                              label: Text(_tr('هذه السنة', 'This year', 'Cette année')),
                              onPressed: () => _setPreset('year'),
                            ),
                            OutlinedButton.icon(
                              onPressed: () => _chooseDate(start: true),
                              icon: const Icon(Icons.calendar_today),
                              label: Text('${_tr('من', 'From', 'Du')}: ${_date(_start)}'),
                            ),
                            OutlinedButton.icon(
                              onPressed: () => _chooseDate(start: false),
                              icon: const Icon(Icons.event),
                              label: Text('${_tr('إلى', 'To', 'Au')}: ${_date(_end)}'),
                            ),
                          ]),
                          Text(
                            _tr(
                              'حركة الفترة من تاريخ البداية إلى النهاية، والأرصدة تراكمية حتى نهاية الفترة.',
                              'Period activity is limited to the selected dates; balances are cumulative through the end date.',
                              'Les mouvements couvrent la période; les soldes sont cumulés jusqu’à sa date de fin.',
                            ),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                      _section(
                        _tr('حركة الفترة', 'Activity during period',
                            'Mouvements de la période'),
                        [
                          _metric(_tr('إجمالي فواتير البيع', 'Sales invoices',
                              'Factures de vente'), 'sales', Icons.point_of_sale),
                          _metric(_tr('مرتجعات العملاء', 'Customer returns',
                              'Retours clients'), 'sales_returns', Icons.assignment_return),
                          _metric(_tr('صافي المبيعات', 'Net sales',
                              'Ventes nettes'), 'net_sales', Icons.trending_up),
                          _metric(_tr('إجمالي فواتير الشراء', 'Purchase invoices',
                              'Factures d’achat'), 'purchases', Icons.shopping_cart),
                          _metric(_tr('مرتجعات الموردين', 'Supplier returns',
                              'Retours fournisseurs'), 'purchase_returns', Icons.keyboard_return),
                          _metric(_tr('صافي المشتريات', 'Net purchases',
                              'Achats nets'), 'net_purchases', Icons.inventory_2),
                          _metric(_tr('تحصيلات العملاء خلال الفترة',
                              'Customer collections', 'Encaissements clients'),
                              'customer_collections', Icons.payments),
                          _metric(_tr('مدفوعات الموردين خلال الفترة',
                              'Supplier payments', 'Paiements fournisseurs'),
                              'supplier_payments', Icons.outbound),
                          _metric(_tr('تكلفة البضاعة المباعة FIFO',
                              'Cost of goods sold (FIFO)', 'Coût des ventes (FIFO)'),
                              'sold_cost', Icons.price_check),
                          _metric(_tr('الربح من البضاعة المباعة',
                              'Profit on sold goods', 'Bénéfice sur ventes'),
                              'gross_profit', Icons.account_balance_wallet,
                              color: Colors.green),
                          _metric(_tr('المصروفات التشغيلية والرواتب',
                              'Operating expenses and payroll',
                              'Charges et salaires'), 'expenses', Icons.money_off),
                          _metric(_tr('صافي الربح بعد المصروفات',
                              'Net profit after expenses',
                              'Bénéfice net après charges'), 'net_profit',
                              Icons.assessment, color: Colors.green),
                        ],
                      ),
                      _section(
                        _tr('الرصيد المتراكم حتى نهاية الفترة',
                            'Cumulative balances at period end',
                            'Soldes cumulés à la fin de période'),
                        [
                          _metric(_tr('المدينون – لنا عند العملاء',
                              'Receivables – customers owe us',
                              'Créances clients'), 'receivables',
                              Icons.call_received, color: Colors.green),
                          _metric(_tr('الدائنون – علينا للموردين',
                              'Payables – we owe suppliers',
                              'Dettes fournisseurs'), 'payables',
                              Icons.call_made, color: Colors.orange),
                          _metric(_tr('صافي المديونية (المدينون ناقص الدائنين)',
                              'Net position (receivables less payables)',
                              'Position nette (créances moins dettes)'),
                              'net_position', Icons.balance),
                        ],
                      ),
                    ],
                  ),
                ),
        ),
      );
}
