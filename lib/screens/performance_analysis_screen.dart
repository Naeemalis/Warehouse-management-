import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart' as pdf;
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:srag_printer/srag_printer.dart';

import '../data/wms_database.dart';
import '../data/performance_analytics.dart';

class PerformanceAnalysisScreen extends StatefulWidget {
  const PerformanceAnalysisScreen({super.key, required this.language});

  final String language;

  @override
  State<PerformanceAnalysisScreen> createState() => _PerformanceAnalysisScreenState();
}

class _PerformanceAnalysisScreenState extends State<PerformanceAnalysisScreen> {
  final WmsDatabase db = WmsDatabase.instance;
  late DateTime start;
  late DateTime end;
  String period = 'month';
  Map<String, int> values = {};
  Map<String, int> previousValues = {};
  bool loading = true;
  bool printing = false;
  String? error;

  bool get isArabic => widget.language == 'ar';
  bool get isFrench => widget.language == 'fr';

  String tr(String ar, String en, String fr) =>
      isArabic ? ar : (isFrench ? fr : en);

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    start = DateTime(now.year, now.month, 1);
    end = DateTime(now.year, now.month, now.day);
    load();
  }

  String dateText(DateTime value) => DateFormat('yyyy-MM-dd').format(value);

  Future<void> load() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final durationDays = end.difference(start).inDays + 1;
      final previousEnd = start.subtract(const Duration(days: 1));
      final previousStart = previousEnd.subtract(Duration(days: durationDays - 1));
      final result = await db.performanceSnapshot(start: start, end: end);
      final previous = await db.performanceSnapshot(start: previousStart, end: previousEnd);
      if (!mounted) return;
      setState(() {
        values = result;
        previousValues = previous;
        loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        error = e.toString();
        loading = false;
      });
    }
  }

  Future<void> choosePeriod(String value) async {
    final now = DateTime.now();
    DateTime nextStart;
    DateTime nextEnd = DateTime(now.year, now.month, now.day);
    if (value == 'day') {
      nextStart = nextEnd;
    } else if (value == 'year') {
      nextStart = DateTime(now.year, 1, 1);
    } else if (value == 'custom') {
      final range = await showDateRangePicker(
        context: context,
        firstDate: DateTime(2000),
        lastDate: DateTime(now.year + 5),
        initialDateRange: DateTimeRange(start: start, end: end),
        helpText: tr('اختر فترة التحليل', 'Select analysis period', 'Choisir la période'),
      );
      if (range == null) return;
      nextStart = range.start;
      nextEnd = range.end;
    } else {
      nextStart = DateTime(now.year, now.month, 1);
    }
    setState(() {
      period = value;
      start = nextStart;
      end = nextEnd;
    });
    await load();
  }

  String money(Object? minor) {
    final amount = ((minor as num?)?.toDouble() ?? 0) / 100;
    return NumberFormat('#,##0.00').format(amount);
  }

  String unavailable = '—';

  String salesComparison() {
    final current = values['sales_minor'] ?? 0;
    final previous = previousValues['sales_minor'] ?? 0;
    final delta = current - previous;
    if (previous == 0) {
      return tr('المبيعات في الفترة السابقة: صفر', 'Previous period sales: zero', 'Ventes de la période précédente : zéro');
    }
    final percent = (delta / previous * 100).abs().toStringAsFixed(1);
    final direction = delta > 0
        ? tr('ارتفاع', 'up', 'en hausse')
        : (delta < 0 ? tr('انخفاض', 'down', 'en baisse') : tr('دون تغيير', 'unchanged', 'inchangé'));
    return '${tr('مقارنة بالفترة السابقة', 'Compared with previous period', 'Comparé à la période précédente')}: $direction $percent%';
  }

  Widget comparisonAndChart() {
    final sales = (values['sales_minor'] ?? 0).toDouble();
    final cost = (values['cogs_minor'] ?? 0).toDouble();
    final gross = (values['gross_profit_minor'] ?? 0).toDouble();
    final maxValue = [sales.abs(), cost.abs(), gross.abs()].fold<double>(0, (a, b) => a > b ? a : b);
    final scale = maxValue == 0 ? 1.0 : maxValue;
    Widget bar(String label, double value, Color color) => Expanded(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          Text(money(value), style: Theme.of(context).textTheme.labelSmall, maxLines: 1),
          const SizedBox(height: 5),
          Container(
            height: (value.abs() / scale * 92).clamp(4.0, 92.0).toDouble(),
            width: 28,
            decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(5)),
          ),
          const SizedBox(height: 6),
          Text(label, style: Theme.of(context).textTheme.labelSmall, textAlign: TextAlign.center),
        ],
      ),
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(tr('مقارنة المبيعات بالفترة السابقة', 'Sales vs previous period', 'Ventes par rapport à la période précédente'),
              style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 5),
            Text(salesComparison(), style: Theme.of(context).textTheme.bodySmall),
            const Divider(height: 22),
            SizedBox(
              height: 142,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  bar(tr('المبيعات', 'Sales', 'Ventes'), sales, Colors.teal),
                  bar(tr('تكلفة المنصرف', 'Issued cost', 'Coût des sorties'), cost, Colors.orange),
                  bar(tr('مجمل الربح', 'Gross profit', 'Marge brute'), gross, Colors.green),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget metric({
    required String title,
    required String value,
    required IconData icon,
    String? note,
    bool available = true,
  }) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            CircleAvatar(
              backgroundColor: Theme.of(context).colorScheme.primaryContainer,
              child: Icon(icon, color: Theme.of(context).colorScheme.onPrimaryContainer),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: Theme.of(context).textTheme.titleSmall),
                  const SizedBox(height: 5),
                  Text(
                    value,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: available ? null : Theme.of(context).colorScheme.outline,
                    ),
                  ),
                  if (note != null) ...[
                    const SizedBox(height: 3),
                    Text(note, style: Theme.of(context).textTheme.bodySmall),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<Uint8List> buildPdf() async {
    await SragFonts.load();
    final documentPdf = pw.Document(
      theme: pw.ThemeData.withFont(base: SragFonts.regular!, bold: SragFonts.bold!),
    );
    final salesChart = (values['sales_minor'] ?? 0).abs();
    final costChart = (values['cogs_minor'] ?? 0).abs();
    final grossChart = (values['gross_profit_minor'] ?? 0).abs();
    final chartMax = [salesChart, costChart, grossChart].fold<int>(0, (a, b) => a > b ? a : b);
    double chartWidth(int value) => chartMax == 0 ? 0 : 140 * value / chartMax;
    final rows = <List<String>>[
      [tr('الأرباح المحققة في الصندوق', 'Cash profit available', 'Bénéfice disponible en caisse'), tr('غير متاح: لا يوجد دفتر صندوق', 'Unavailable: no cash ledger', 'Indisponible : aucun journal de caisse')],
      [tr('رصيد الصندوق الفعلي', 'Cashbox balance', 'Solde de caisse'), tr('غير متاح: لا يوجد دفتر صندوق', 'Unavailable: no cash ledger', 'Indisponible : aucun journal de caisse')],
      [tr('إجمالي المبيعات', 'Total sales', 'Ventes totales'), money(values['sales_minor'])],
      [tr('إجمالي الإيرادات', 'Total revenue', 'Revenus totaux'), money(values['revenue_minor'])],
      [tr('المصروفات التشغيلية', 'Operating expenses', 'Charges opérationnelles'), tr('غير متاح: المصروفات غير مسجلة', 'Unavailable: expenses are not recorded', 'Indisponible : charges non enregistrées')],
      [tr('إجمالي المدينون', 'Total receivables', 'Total des créances'), money(values['receivables_minor'])],
      [tr('إجمالي الدائنون', 'Total payables', 'Total des dettes fournisseurs'), money(values['payables_minor'])],
      [tr('مجمل الربح قبل المصروفات', 'Gross profit before expenses', 'Marge brute avant charges'), money(values['gross_profit_minor'])],
      [tr('مبيعات الفترة السابقة للمقارنة', 'Previous-period sales for comparison', 'Ventes de la période précédente'), money(previousValues['sales_minor'])],
    ];
    documentPdf.addPage(pw.MultiPage(
      pageFormat: pdf.PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(28),
      build: (context) => [
        pw.Directionality(
          textDirection: ui.TextDirection.rtl,
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.stretch,
            children: [
              pw.Center(child: pw.Text('NaeemSoft WMS', style: pw.TextStyle(font: SragFonts.bold!, fontSize: 20))),
              pw.SizedBox(height: 4),
              pw.Center(child: pw.Text(tr('تحليل الأداء المالي', 'Financial Performance Analysis', 'Analyse de la performance financière'), style: pw.TextStyle(font: SragFonts.bold!, fontSize: 16))),
              pw.SizedBox(height: 12),
              pw.Text('${tr('الفترة', 'Period', 'Période')}: ${dateText(start)} — ${dateText(end)}'),
              pw.Text('${tr('تاريخ الطباعة', 'Printed on', 'Imprimé le')}: ${DateFormat('yyyy-MM-dd HH:mm').format(DateTime.now())}'),
              pw.SizedBox(height: 14),
              pw.Table(
                border: pw.TableBorder.all(color: pdf.PdfColors.grey600, width: .5),
                columnWidths: {0: const pw.FlexColumnWidth(2), 1: const pw.FlexColumnWidth(2)},
                children: [
                  pw.TableRow(
                    decoration: const pw.BoxDecoration(color: pdf.PdfColors.grey300),
                    children: [
                      tr('المؤشر المالي', 'Financial metric', 'Indicateur financier'),
                      tr('القيمة', 'Value', 'Valeur'),
                    ].map((v) => pw.Padding(padding: const pw.EdgeInsets.all(7), child: pw.Text(v, style: pw.TextStyle(font: SragFonts.bold!, fontSize: 10)))).toList(),
                  ),
                  ...rows.map((row) => pw.TableRow(
                    children: row.map((v) => pw.Padding(padding: const pw.EdgeInsets.all(7), child: pw.Text(v, style: const pw.TextStyle(fontSize: 9)))).toList(),
                  )),
                ],
              ),
              pw.SizedBox(height: 12),
              pw.Text(tr('مخطط المبيعات والتكلفة ومجمل الربح', 'Sales, cost and gross-profit chart', 'Graphique des ventes, coûts et marge brute'),
                style: pw.TextStyle(font: SragFonts.bold!, fontSize: 10)),
              pw.SizedBox(height: 7),
              pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                children: [
                  [tr('المبيعات', 'Sales', 'Ventes'), salesChart, pdf.PdfColors.teal],
                  [tr('تكلفة المنصرف', 'Issued cost', 'Coût des sorties'), costChart, pdf.PdfColors.orange],
                  [tr('مجمل الربح', 'Gross profit', 'Marge brute'), grossChart, pdf.PdfColors.green],
                ].map((item) => pw.Padding(
                  padding: const pw.EdgeInsets.symmetric(vertical: 4),
                  child: pw.Row(children: [
                    pw.SizedBox(width: 90, child: pw.Text(item[0] as String, style: const pw.TextStyle(fontSize: 8))),
                    pw.Container(width: chartWidth(item[1] as int), height: 9, color: item[2] as pdf.PdfColor),
                    pw.SizedBox(width: 6),
                    pw.Text(money(item[1]), style: const pw.TextStyle(fontSize: 8)),
                  ]),
                )).toList(),
              ),
              pw.SizedBox(height: 12),
              pw.Text(
                tr(
                  'ملاحظة: الإيرادات المعروضة حالياً هي المبيعات المعتمدة فقط. مجمل الربح = المبيعات ناقص تكلفة البضاعة المصروفة وفق تخصيص دفعات المخزون. لا يمثل ذلك ربحاً نقدياً في الصندوق.',
                  'Note: revenue currently includes approved sales only. Gross profit is sales less the cost of issued goods based on stock-batch allocations; it is not cash profit.',
                  'Note : les revenus comprennent uniquement les ventes approuvées. La marge brute correspond aux ventes moins le coût des articles sortis selon les lots ; ce n’est pas un bénéfice en caisse.',
                ),
                style: const pw.TextStyle(fontSize: 8),
              ),
              pw.SizedBox(height: 8),
              pw.Text(
                tr('بيانات اسم المؤسسة وشعارها وعنوانها غير متوفرة بعد في إعدادات هذا الفرع.', 'Organization name, logo and address are not yet available in this branch settings.', 'Le nom, le logo et l’adresse de l’organisation ne sont pas encore configurés dans cette branche.'),
                style: const pw.TextStyle(fontSize: 8),
              ),
            ],
          ),
        ),
      ],
    ));
    return documentPdf.save();
  }

  Future<void> printReport() async {
    setState(() => printing = true);
    try {
      final bytes = await buildPdf();
      await Printing.layoutPdf(
        name: 'naeemsoft-performance-${dateText(start)}-${dateText(end)}.pdf',
        onLayout: (_) async => bytes,
      );
    } finally {
      if (mounted) setState(() => printing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rtl = isArabic;
    return Directionality(
      textDirection: rtl ? ui.TextDirection.rtl : ui.TextDirection.ltr,
      child: Scaffold(
        appBar: AppBar(
          title: Text(tr('تحليل الأداء', 'Performance Analysis', 'Analyse de performance')),
          actions: [
            IconButton(
              tooltip: tr('طباعة التقرير', 'Print report', 'Imprimer le rapport'),
              onPressed: loading || printing || error != null ? null : printReport,
              icon: printing
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.print),
            ),
          ],
        ),
        body: RefreshIndicator(
          onRefresh: load,
          child: ListView(
            padding: const EdgeInsets.all(12),
            children: [
              DropdownButtonFormField<String>(
                value: period,
                decoration: InputDecoration(labelText: tr('فترة التحليل', 'Analysis period', 'Période d’analyse')),
                items: [
                  DropdownMenuItem(value: 'day', child: Text(tr('اليوم', 'Today', 'Aujourd’hui'))),
                  DropdownMenuItem(value: 'month', child: Text(tr('هذا الشهر', 'This month', 'Ce mois'))),
                  DropdownMenuItem(value: 'year', child: Text(tr('هذه السنة', 'This year', 'Cette année'))),
                  DropdownMenuItem(value: 'custom', child: Text(tr('فترة مخصصة', 'Custom range', 'Période personnalisée'))),
                ],
                onChanged: (v) { if (v != null) choosePeriod(v); },
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () async {
                  final range = await showDateRangePicker(
                    context: context,
                    firstDate: DateTime(2000),
                    lastDate: DateTime(DateTime.now().year + 5),
                    initialDateRange: DateTimeRange(start: start, end: end),
                  );
                  if (range == null) return;
                  setState(() { period = 'custom'; start = range.start; end = range.end; });
                  await load();
                },
                icon: const Icon(Icons.date_range),
                label: Text('${dateText(start)}  —  ${dateText(end)}'),
              ),
              const SizedBox(height: 8),
              if (loading) const Padding(
                padding: EdgeInsets.all(28),
                child: Center(child: CircularProgressIndicator()),
              ) else if (error != null)
                Card(child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Text('${tr('تعذر تحميل التحليل', 'Could not load analysis', 'Impossible de charger l’analyse')}: $error'),
                ))
              else ...[
                comparisonAndChart(),
                metric(
                  title: tr('الأرباح المحققة في الصندوق', 'Cash profit available', 'Bénéfice disponible en caisse'),
                  value: unavailable,
                  icon: Icons.savings_outlined,
                  note: tr('غير متاح حتى إضافة دفتر الصندوق والمصروفات', 'Requires a cash ledger and expense records', 'Nécessite un journal de caisse et les dépenses'),
                  available: false,
                ),
                metric(
                  title: tr('رصيد الصندوق الفعلي', 'Cashbox balance', 'Solde de caisse'),
                  value: unavailable,
                  icon: Icons.account_balance_wallet_outlined,
                  note: tr('لا يوجد حالياً سجل موحد للقبض والصرف النقدي', 'No unified cash-in/cash-out ledger yet', 'Aucun journal unifié des entrées et sorties de caisse'),
                  available: false,
                ),
                metric(
                  title: tr('إجمالي المبيعات', 'Total sales', 'Ventes totales'),
                  value: money(values['sales_minor']),
                  icon: Icons.point_of_sale,
                ),
                metric(
                  title: tr('إجمالي الإيرادات', 'Total revenue', 'Revenus totaux'),
                  value: money(values['revenue_minor']),
                  icon: Icons.trending_up,
                  note: tr('المبيعات المعتمدة فقط؛ لا توجد مصادر إيراد أخرى مسجلة', 'Approved sales only; no other revenue sources are recorded', 'Ventes approuvées uniquement ; aucune autre source de revenus enregistrée'),
                ),
                metric(
                  title: tr('المصروفات التشغيلية', 'Operating expenses', 'Charges opérationnelles'),
                  value: unavailable,
                  icon: Icons.receipt_long_outlined,
                  note: tr('لا توجد شاشة أو قيود مصروفات في هذا الإصدار', 'No expense-entry module exists in this version', 'Aucun module de saisie des charges dans cette version'),
                  available: false,
                ),
                metric(
                  title: tr('إجمالي المدينون', 'Total receivables', 'Total des créances'),
                  value: money(values['receivables_minor']),
                  icon: Icons.person_search_outlined,
                  note: tr('الرصيد المستحق من العملاء حتى نهاية الفترة', 'Customer balance due through the end of the period', 'Solde dû par les clients à la fin de la période'),
                ),
                metric(
                  title: tr('إجمالي الدائنون', 'Total payables', 'Total des dettes fournisseurs'),
                  value: money(values['payables_minor']),
                  icon: Icons.local_shipping_outlined,
                  note: tr('الرصيد المستحق للموردين حتى نهاية الفترة', 'Supplier balance due through the end of the period', 'Solde dû aux fournisseurs à la fin de la période'),
                ),
                metric(
                  title: tr('مجمل الربح قبل المصروفات', 'Gross profit before expenses', 'Marge brute avant charges'),
                  value: money(values['gross_profit_minor']),
                  icon: Icons.insights_outlined,
                  note: tr('المبيعات ناقص تكلفة البضاعة المصروفة وفق دفعات المخزون؛ ليس ربح الصندوق', 'Sales less issued-goods cost by stock batch; not cash profit', 'Ventes moins coût des sorties par lot ; ce n’est pas le bénéfice en caisse'),
                ),
              ],
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: loading || printing || error != null ? null : printReport,
                icon: const Icon(Icons.print),
                label: Text(tr('طباعة تقرير تحليل الأداء', 'Print performance report', 'Imprimer le rapport de performance')),
              ),
              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
    );
  }
}
