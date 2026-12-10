import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:srag_printer/srag_printer.dart';
import 'pdf_fonts.dart';
import 'package:sqflite/sqflite.dart';
import 'data/wms_database.dart';

class DailyFinancialReportScreen extends StatefulWidget {
  const DailyFinancialReportScreen({super.key,required this.language,required this.currencyCode});
  final String language;
  final String currencyCode;
  @override
  State<DailyFinancialReportScreen> createState()=>_DailyFinancialReportScreenState();
}

class _DailyFinancialReportScreenState extends State<DailyFinancialReportScreen>{
  final db=WmsDatabase.instance;
  DateTime selected=DateTime.now();
  bool loading=true;
  int sales=0,customerReturns=0,cogs=0,grossProfit=0,operatingExpenses=0,salaryPayments=0,netProfit=0;
  int purchases=0,supplierReturns=0,supplierPayments=0;
  int cashOpening=0,cashIn=0,cashOut=0,cashClosing=0;
  int inventoryOpeningValue=0,inventoryClosingValue=0;
  int inventoryOpeningProducts=0,inventoryClosingProducts=0;
  bool get ar=>widget.language=='ar';
  String tr(String a,String e,String f)=>ar?a:(widget.language=='fr'?f:e);
  String get day=>'${selected.year.toString().padLeft(4,'0')}-${selected.month.toString().padLeft(2,'0')}-${selected.day.toString().padLeft(2,'0')}';
  String money(num value)=>'${(value/1000).toStringAsFixed(3)} ${widget.currencyCode}';
  @override void initState(){super.initState();refresh();}

  Future<int> _sum(Database database,String sql,List<Object?> args)async{
    final rows=await database.rawQuery(sql,args);
    return (rows.first.values.first as num?)?.round()??0;
  }

  Future<int> _inventoryValue(Database database,String asOf)async{
    return _sum(database,"""
      SELECT COALESCE(SUM(
        (b.received_quantity_base-COALESCE((
          SELECT SUM(CASE
            WHEN m.direction='OUT' THEN a.quantity_base
            WHEN m.direction='IN' AND d.kind='return_in' AND d.party_type='customer' THEN -a.quantity_base
            ELSE 0 END)
          FROM stock_movement_allocations a
          JOIN stock_movements m ON m.id=a.stock_movement_id
          JOIN documents d ON d.id=m.document_id
          WHERE a.batch_id=b.id AND d.status='approved'
            AND substr(COALESCE(d.approved_at,d.created_at),1,10)<=?
        ),0))*rl.unit_price_minor/NULLIF(rl.factor_to_base_snapshot,0)
      ),0) value
      FROM stock_batches b
      JOIN documents bd ON bd.id=b.receipt_document_id
      JOIN document_lines rl ON rl.id=b.receipt_document_line_id
      WHERE bd.status='approved'
        AND substr(COALESCE(bd.approved_at,bd.created_at),1,10)<=?
    """,[asOf,asOf]);
  }

  Future<int> _inventoryProductCount(Database database,String asOf)async{
    final rows=await database.rawQuery("""
      SELECT COUNT(*) count FROM (
        SELECT m.product_id,SUM(CASE WHEN m.direction='IN' THEN m.quantity_base ELSE -m.quantity_base END) balance
        FROM stock_movements m JOIN documents d ON d.id=m.document_id
        WHERE d.status='approved' AND substr(COALESCE(d.approved_at,d.created_at),1,10)<=?
        GROUP BY m.product_id HAVING balance>0.000001
      )
    """,[asOf]);
    return (rows.first['count'] as num).toInt();
  }

  Future<void> refresh()async{
    setState(()=>loading=true);
    try{
      final database=await db.database;
      final priorDay=DateTime(selected.year,selected.month,selected.day).subtract(const Duration(days:1));
      final prior=priorDay.toIso8601String().substring(0,10);
      sales=await _sum(database,"""
        SELECT COALESCE(SUM(l.entered_quantity*l.unit_price_minor),0)
        FROM documents d JOIN document_lines l ON l.document_id=d.id
        WHERE d.kind='issue' AND d.document_type='sale' AND d.status='approved'
          AND substr(COALESCE(d.approved_at,d.created_at),1,10)=?
      """,[day]);
      customerReturns=await _sum(database,"""
        SELECT COALESCE(SUM(l.entered_quantity*l.unit_price_minor),0)
        FROM documents d JOIN document_lines l ON l.document_id=d.id
        WHERE d.kind='return_in' AND d.party_type='customer' AND d.status='approved'
          AND substr(COALESCE(d.approved_at,d.created_at),1,10)=?
      """,[day]);
      cogs=await _sum(database,"""
        SELECT COALESCE(SUM(CASE WHEN m.direction='OUT' THEN 1 ELSE -1 END
          * a.quantity_base*rl.unit_price_minor/NULLIF(rl.factor_to_base_snapshot,0)),0)
        FROM stock_movement_allocations a
        JOIN stock_movements m ON m.id=a.stock_movement_id
        JOIN documents d ON d.id=m.document_id
        JOIN stock_batches b ON b.id=a.batch_id
        JOIN document_lines rl ON rl.id=b.receipt_document_line_id
        WHERE ((m.direction='OUT' AND d.kind='issue' AND d.document_type='sale')
          OR (m.direction='IN' AND d.kind='return_in' AND d.party_type='customer'))
          AND d.status='approved' AND substr(COALESCE(d.approved_at,d.created_at),1,10)=?
      """,[day]);
      purchases=await _sum(database,"""
        SELECT COALESCE(SUM(l.entered_quantity*l.unit_price_minor),0)
        FROM documents d JOIN document_lines l ON l.document_id=d.id
        WHERE d.kind='receipt' AND d.status='approved'
          AND COALESCE(d.document_type,'standard')<>'opening_stock'
          AND substr(COALESCE(d.approved_at,d.created_at),1,10)=?
      """,[day]);
      supplierReturns=await _sum(database,"""
        SELECT COALESCE(SUM(l.entered_quantity*l.unit_price_minor),0)
        FROM documents d JOIN document_lines l ON l.document_id=d.id
        WHERE d.kind='return_out' AND d.party_type='supplier' AND d.status='approved'
          AND substr(COALESCE(d.approved_at,d.created_at),1,10)=?
      """,[day]);
      supplierPayments=await _sum(database,"""
        SELECT COALESCE(SUM(amount_minor),0) FROM supplier_payments WHERE substr(payment_date,1,10)=?
      """,[day]);
      operatingExpenses=await _sum(database,"""
        SELECT COALESCE(SUM(amount_minor),0) FROM cashbox_transactions
        WHERE transaction_type='operating_expense' AND direction='OUT' AND substr(created_at,1,10)=?
      """,[day]);
      salaryPayments=await _sum(database,"""
        SELECT COALESCE(SUM(amount_minor),0) FROM cashbox_transactions
        WHERE transaction_type='salary_payment' AND direction='OUT' AND substr(created_at,1,10)=?
      """,[day]);
      final seed=await database.query('app_settings',columns:['setting_value'],where:'setting_key=?',whereArgs:['cashbox_opening_balance_minor'],limit:1);
      final seedValue=seed.isEmpty?0:(int.tryParse(seed.first['setting_value'] as String)??0);
      final cashBefore=await _sum(database,"""
        SELECT COALESCE(SUM(CASE WHEN direction='IN' THEN amount_minor ELSE -amount_minor END),0)
        FROM cashbox_transactions WHERE substr(created_at,1,10)<?
      """,[day]);
      cashOpening=seedValue+cashBefore;
      cashIn=await _sum(database,"""
        SELECT COALESCE(SUM(amount_minor),0) FROM cashbox_transactions
        WHERE direction='IN' AND substr(created_at,1,10)=?
      """,[day]);
      cashOut=await _sum(database,"""
        SELECT COALESCE(SUM(amount_minor),0) FROM cashbox_transactions
        WHERE direction='OUT' AND substr(created_at,1,10)=?
      """,[day]);
      cashClosing=cashOpening+cashIn-cashOut;
      grossProfit=(sales-customerReturns)-cogs;
      netProfit=grossProfit-operatingExpenses-salaryPayments;
      inventoryOpeningValue=await _inventoryValue(database,prior);
      inventoryClosingValue=await _inventoryValue(database,day);
      inventoryOpeningProducts=await _inventoryProductCount(database,prior);
      inventoryClosingProducts=await _inventoryProductCount(database,day);
      if(mounted)setState(()=>loading=false);
    }catch(e){
      if(mounted)setState(()=>loading=false);
      if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(e.toString())));
    }
  }

  Future<Uint8List> _buildDailyReportPdf() async {
    await NaeemPdfFonts.load();
    final profile = await db.companyProfile();
    final pdf = pw.Document(theme: pw.ThemeData.withFont(
      base: NaeemPdfFonts.regular!, bold: NaeemPdfFonts.bold!,
    ));
    final rtl = ar;
    final direction = rtl ? pw.TextDirection.rtl : pw.TextDirection.ltr;
    pw.Widget line(String label, Object value, {bool bold = false}) {
      final style = pw.TextStyle(
        font: bold ? NaeemPdfFonts.bold! : NaeemPdfFonts.regular!,
        fontSize: bold ? 10 : 9,
      );
      return pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 2),
        child: pw.Directionality(
          textDirection: direction,
          child: pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.SizedBox(
                width: 145,
                child: pw.Directionality(
                  textDirection: direction,
                  child: pw.Text(label, textAlign: rtl ? pw.TextAlign.right : pw.TextAlign.left, style: style),
                ),
              ),
              pw.SizedBox(width: 8),
              pw.Expanded(
                child: pw.Directionality(
                  textDirection: pw.TextDirection.ltr,
                  child: pw.Text(value.toString(), textAlign: pw.TextAlign.left, style: style),
                ),
              ),
            ],
          ),
        ),
      );
    }
    final title = tr('الإقفال والنتيجة المالية اليومية','Daily close & financial result','Clôture et résultat financier quotidien');
    final sections = <List<Object>>[
      [tr('أولاً: نتيجة النشاط','1. Operating result','1. Résultat de l’activité'),
        tr('إجمالي المبيعات المعتمدة','Approved sales','Ventes approuvées'),sales,
        tr('مرتجعات العملاء','Customer returns','Retours clients'),customerReturns,
        tr('صافي المبيعات','Net sales','Ventes nettes'),sales-customerReturns,
        tr('تكلفة البضاعة المباعة FIFO','Cost of goods sold (FIFO)','Coût des ventes FIFO'),cogs,
        tr('مجمل الربح','Gross profit','Marge brute'),grossProfit,
        tr('المصروفات التشغيلية','Operating expenses','Charges d’exploitation'),operatingExpenses,
        tr('الرواتب المدفوعة','Payroll paid','Salaires payés'),salaryPayments,
        tr('صافي نتيجة اليوم','Daily net result','Résultat net du jour'),netProfit],
      [tr('ثانياً: المشتريات والموردون','2. Purchases & suppliers','2. Achats et fournisseurs'),
        tr('فواتير المشتريات المعتمدة','Approved purchase invoices','Factures d’achat approuvées'),purchases,
        tr('مرتجعات الموردين','Supplier returns','Retours fournisseurs'),supplierReturns,
        tr('صافي المشتريات','Net purchases','Achats nets'),purchases-supplierReturns,
        tr('دفعات الموردين','Supplier payments','Paiements fournisseurs'),supplierPayments],
      [tr('ثالثاً: حركة الصندوق','3. Cash movement','3. Mouvements de caisse'),
        tr('رصيد أول اليوم','Opening cash balance','Solde initial'),cashOpening,
        tr('المقبوضات النقدية','Cash received','Encaissements'),cashIn,
        tr('المدفوعات النقدية','Cash paid','Décaissements'),cashOut,
        tr('رصيد آخر اليوم','Closing cash balance','Solde final'),cashClosing],
      [tr('رابعاً: تقييم المخزون','4. Inventory valuation','4. Valorisation du stock'),
        tr('قيمة مخزون أول اليوم','Opening inventory value','Valeur du stock initial'),inventoryOpeningValue,
        tr('قيمة مخزون آخر اليوم','Closing inventory value','Valeur du stock final'),inventoryClosingValue,
        tr('عدد المنتجات أول اليوم','Products at opening','Produits à l’ouverture'),inventoryOpeningProducts,
        tr('عدد المنتجات آخر اليوم','Products at closing','Produits à la clôture'),inventoryClosingProducts],
    ];
    pdf.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      footer: (context) => pw.Directionality(
        textDirection: pw.TextDirection.ltr,
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          crossAxisAlignment: pw.CrossAxisAlignment.end,
          children: [
            pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              mainAxisSize: pw.MainAxisSize.min,
              children: [
                pw.Directionality(
                  textDirection: rtl ? pw.TextDirection.rtl : pw.TextDirection.ltr,
                  child: pw.Text(rtl ? 'المطوّر' : 'Developer', style: const pw.TextStyle(fontSize: 8)),
                ),
                pw.Text('Naeem Ali Saleh', style: const pw.TextStyle(fontSize: 7)),
                pw.Text('+25377250484 | engnaeemsaleh@gmail.com', style: const pw.TextStyle(fontSize: 7)),
              ],
            ),
            pw.Row(children: [
              pw.Directionality(
                textDirection: direction,
                child: pw.Text(tr('صفحة','Page','Page'), style: const pw.TextStyle(fontSize: 7)),
              ),
              pw.SizedBox(width: 4),
              pw.Text('${context.pageNumber}/${context.pagesCount}', style: const pw.TextStyle(fontSize: 7)),
            ]),
          ],
        ),
      ),
      build: (context) => [
        pw.Directionality(textDirection: direction, child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            if ((profile['company_name'] ?? '').trim().isNotEmpty)
              pw.Center(child: pw.Text(profile['company_name']!, style: pw.TextStyle(font: NaeemPdfFonts.bold!, fontSize: 17))),
            if ((profile['company_address'] ?? '').trim().isNotEmpty)
              pw.Center(child: pw.Text(profile['company_address']!, style: pw.TextStyle(font: NaeemPdfFonts.regular!, fontSize: 8))),
            if ((profile['company_phone'] ?? '').trim().isNotEmpty)
              pw.Center(child: pw.Text(profile['company_phone']!, style: pw.TextStyle(font: NaeemPdfFonts.regular!, fontSize: 8))),
            pw.SizedBox(height: 10),
            pw.Center(child: pw.Text(title, style: pw.TextStyle(font: NaeemPdfFonts.bold!, fontSize: 15))),
            pw.SizedBox(height: 5),
            line(tr('تاريخ التقرير','Report date','Date du rapport'), day),
            pw.SizedBox(height: 10),
            for (final section in sections) ...[
              pw.Text(section.first.toString(), style: pw.TextStyle(font: NaeemPdfFonts.bold!, fontSize: 11)),
              pw.SizedBox(height: 4),
              for (var i = 1; i + 1 < section.length; i += 2)
                line(section[i].toString(), section[i+1], bold: i == section.length - 2),
              pw.SizedBox(height: 9),
            ],
          ],
        )),
      ],
    ));
    return pdf.save();
  }

  Future<void> _printDailyReport() async {
    try {
      final bytes = await _buildDailyReportPdf();
      await Printing.layoutPdf(
        name: 'daily-financial-report-$day.pdf',
        onLayout: (_) async => bytes,
      );
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${tr('تعذر إنشاء التقرير','Could not create report','Impossible de créer le rapport')}: $e')),
      );
    }
  }

  Future<void> chooseDate()async{
    final picked=await showDatePicker(context:context,initialDate:selected,firstDate:DateTime(2000),lastDate:DateTime.now());
    if(picked==null)return;
    setState(()=>selected=picked);
    await refresh();
  }

  Widget metric(String label,int value,IconData icon)=>Card(child:ListTile(
    leading:Icon(icon),title:Text(label),trailing:Text(money(value),style:const TextStyle(fontWeight:FontWeight.bold)),
  ));

  @override Widget build(BuildContext context)=>Directionality(
    textDirection:ar?TextDirection.rtl:TextDirection.ltr,
    child:Scaffold(
      appBar:AppBar(title:Text(tr('الإقفال والنتيجة المالية اليومية','Daily close & financial result','Clôture et résultat financier quotidien')),actions:[
        IconButton(onPressed:chooseDate,icon:const Icon(Icons.calendar_month),tooltip:tr('اختيار التاريخ','Choose date','Choisir la date')),
        IconButton(onPressed:refresh,icon:const Icon(Icons.refresh)),
        IconButton(onPressed:loading?null:_printDailyReport,icon:const Icon(Icons.print),tooltip:tr('طباعة التقرير','Print report','Imprimer le rapport')),
      ]),
      body:loading?const Center(child:CircularProgressIndicator()):RefreshIndicator(
        onRefresh:refresh,child:ListView(padding:const EdgeInsets.all(12),children:[
          Card(child:ListTile(
            leading:const Icon(Icons.event),
            title:Text(tr('تاريخ التقرير','Report date','Date du rapport')),
            subtitle:Text(day),
            trailing:TextButton(onPressed:chooseDate,child:Text(tr('تغيير','Change','Modifier'))),
          )),
          Text(tr('أولاً: نتيجة النشاط','1. Operating result','1. Résultat de l’activité'),style:Theme.of(context).textTheme.titleMedium),
          metric(tr('إجمالي المبيعات المعتمدة','Approved sales','Ventes approuvées'),sales,Icons.point_of_sale),
          metric(tr('مرتجعات العملاء','Customer returns','Retours clients'),customerReturns,Icons.assignment_return),
          metric(tr('صافي المبيعات','Net sales','Ventes nettes'),sales-customerReturns,Icons.receipt_long),
          metric(tr('تكلفة البضاعة المباعة FIFO','Cost of goods sold (FIFO)','Coût des ventes FIFO'),cogs,Icons.inventory_2),
          metric(tr('مجمل الربح','Gross profit','Marge brute'),grossProfit,Icons.trending_up),
          metric(tr('المصروفات التشغيلية','Operating expenses','Charges d’exploitation'),operatingExpenses,Icons.money_off),
          metric(tr('الرواتب المدفوعة','Payroll paid','Salaires payés'),salaryPayments,Icons.badge_outlined),
          Card(color:Theme.of(context).colorScheme.primaryContainer,child:ListTile(
            leading:const Icon(Icons.account_balance),
            title:Text(tr('صافي نتيجة اليوم بعد المصروفات والرواتب المدفوعة','Daily net result after expenses and payroll paid','Résultat net quotidien après charges et salaires payés'),style:const TextStyle(fontWeight:FontWeight.bold)),
            trailing:Text(money(netProfit),style:Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight:FontWeight.bold)),
          )),
          const SizedBox(height:10),
          Text(tr('ثانياً: المشتريات والتسويات مع الموردين','2. Purchases & supplier settlements','2. Achats et règlements fournisseurs'),style:Theme.of(context).textTheme.titleMedium),
          metric(tr('فواتير المشتريات المعتمدة','Approved purchase invoices','Factures d’achat approuvées'),purchases,Icons.shopping_cart),
          metric(tr('مرتجعات الموردين','Supplier returns','Retours fournisseurs'),supplierReturns,Icons.assignment_returned),
          metric(tr('صافي المشتريات','Net purchases','Achats nets'),purchases-supplierReturns,Icons.inventory),
          metric(tr('دفعات الموردين المسجلة اليوم (كل الطرق)','Supplier payments recorded today (all methods)','Paiements fournisseurs du jour (tous moyens)'),supplierPayments,Icons.payments),
          const SizedBox(height:10),
          Text(tr('ثالثاً: حركة الصندوق','3. Cash movement','3. Mouvements de caisse'),style:Theme.of(context).textTheme.titleMedium),
          metric(tr('رصيد أول اليوم','Opening cash balance','Solde initial de caisse'),cashOpening,Icons.account_balance_wallet),
          metric(tr('المقبوضات النقدية','Cash received','Encaissements'),cashIn,Icons.south_west),
          metric(tr('المدفوعات النقدية','Cash paid','Décaissements'),cashOut,Icons.north_east),
          metric(tr('رصيد آخر اليوم','Closing cash balance','Solde final de caisse'),cashClosing,Icons.wallet),
          const SizedBox(height:10),
          Text(tr('رابعاً: تقييم المخزون بالتكلفة','4. Inventory valuation at cost','4. Valorisation du stock au coût'),style:Theme.of(context).textTheme.titleMedium),
          metric(tr('قيمة مخزون أول اليوم','Opening inventory value','Valeur du stock initial du jour'),inventoryOpeningValue,Icons.inventory_2_outlined),
          metric(tr('قيمة مخزون آخر اليوم','Closing inventory value','Valeur du stock final du jour'),inventoryClosingValue,Icons.warehouse),
          Card(child:ListTile(
            title:Text(tr('عدد المنتجات ذات الرصيد أول اليوم / آخر اليوم','Products with stock at opening / closing','Produits en stock à l’ouverture / clôture')),
            trailing:Text('$inventoryOpeningProducts / $inventoryClosingProducts',style:const TextStyle(fontWeight:FontWeight.bold)),
          )),
          const SizedBox(height:12),
          Text(tr('قواعد الحساب: الربح = صافي المبيعات − تكلفة البضاعة المباعة − المصروفات التشغيلية − الرواتب المدفوعة. المشتريات لا تخصم مرة ثانية من الربح؛ أثرها يظهر في تكلفة البضاعة عند البيع. مخزون أول اليوم هو رصيد نهاية اليوم السابق، ويُقيّم بالتكلفة من دفعات FIFO.','Calculation rules: profit = net sales − COGS − operating expenses − payroll paid. Purchases are not deducted again from profit; their cost is recognized through COGS when sold. Opening inventory equals the previous day’s closing balance and is valued at FIFO cost.','Règles : résultat = ventes nettes − coût des ventes − charges d’exploitation − salaires payés. Les achats ne sont pas déduits une seconde fois ; leur coût est reconnu lors de la vente. Le stock initial correspond au stock final de la veille, évalué au coût FIFO.')),
          const SizedBox(height:10),
        ]),
      ),
    ),
  );
}
