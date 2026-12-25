import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'pdf_fonts.dart';
import 'package:sqflite/sqflite.dart';
import 'data/wms_database.dart';
import 'financial_position_report_screen.dart';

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
  double expiredRemainingQty=0,damagedWrittenOffQty=0,expiredWrittenOffQty=0,wasteWrittenOffQty=0;
  int inventoryWriteOffCost=0;
  List<Map<String,Object?>> customers=[];
  List<Map<String,Object?>> customerPaymentRows=[];
  int? selectedCustomerId;
  int customerPayments=0;
  bool get ar=>widget.language=='ar';
  String tr(String a,String e,String f)=>ar?a:(widget.language=='fr'?f:e);
  String get day=>'${selected.year.toString().padLeft(4,'0')}-${selected.month.toString().padLeft(2,'0')}-${selected.day.toString().padLeft(2,'0')}';
  String money(num value)=>'${(value/1000).toStringAsFixed(3)} ${widget.currencyCode}';
  String monthLabel(String value) {
    final month=int.tryParse(value.substring(5,7))??1;
    const arMonths=['يناير','فبراير','مارس','أبريل','مايو','يونيو','يوليو','أغسطس','سبتمبر','أكتوبر','نوفمبر','ديسمبر'];
    const enMonths=['January','February','March','April','May','June','July','August','September','October','November','December'];
    const frMonths=['janvier','février','mars','avril','mai','juin','juillet','août','septembre','octobre','novembre','décembre'];
    final names=ar?arMonths:(widget.language=='fr'?frMonths:enMonths);
    return '${names[month.clamp(1,12).toInt()-1]} ${value.substring(0,4)}';
  }
  @override void initState(){super.initState();refresh();}

  Future<int> _sum(Database database,String sql,List<Object?> args)async{
    final rows=await database.rawQuery(sql,args);
    return (rows.first.values.first as num?)?.round()??0;
  }

  Future<double> _sumDouble(Database database,String sql,List<Object?> args)async{
    final rows=await database.rawQuery(sql,args);
    return (rows.first.values.first as num?)?.toDouble()??0;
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
      customers=await database.query('customers',columns:['id','name'],orderBy:'name COLLATE NOCASE');
      final paymentCustomerFilter=selectedCustomerId==null?'':' AND cp.customer_id=?';
      final paymentArgs=<Object?>[day,day];
      if(selectedCustomerId!=null)paymentArgs.add(selectedCustomerId);
      final dailyPayments=await database.rawQuery("""
        SELECT cp.id,cp.customer_id,c.name AS customer_name,cp.amount_minor,
          cp.payment_date,cp.applies_to_month,cp.notes,cp.payment_method,
          CASE WHEN cp.applies_to_month IS NULL THEN 0 ELSE COALESCE((
            SELECT SUM(l.entered_quantity*l.unit_price_minor)
            FROM documents d JOIN document_lines l ON l.document_id=d.id
            WHERE d.kind='issue' AND d.status='approved'
              AND d.party_type='customer' AND d.party_id=cp.customer_id
              AND substr(COALESCE(d.approved_at,d.created_at),1,7)=cp.applies_to_month
          ),0) END AS month_debit_minor,
          CASE WHEN cp.applies_to_month IS NULL THEN 0 ELSE COALESCE((
            SELECT SUM(l.entered_quantity*l.unit_price_minor)
            FROM documents d JOIN document_lines l ON l.document_id=d.id
            WHERE d.kind='return_in' AND d.status='approved'
              AND d.party_type='customer' AND d.party_id=cp.customer_id
              AND substr(COALESCE(d.approved_at,d.created_at),1,7)=cp.applies_to_month
          ),0) END AS month_returns_minor,
          CASE WHEN cp.applies_to_month IS NULL THEN 0 ELSE COALESCE((
            SELECT SUM(pp.amount_minor) FROM customer_payments pp
            WHERE pp.customer_id=cp.customer_id
              AND pp.applies_to_month=cp.applies_to_month
              AND substr(pp.payment_date,1,10)<=?
          ),0) END AS month_paid_to_date_minor
        FROM customer_payments cp
        JOIN customers c ON c.id=cp.customer_id
        WHERE substr(cp.payment_date,1,10)=? ${paymentCustomerFilter}
        ORDER BY c.name COLLATE NOCASE,cp.applies_to_month,cp.id
      """,paymentArgs);
      customerPaymentRows=dailyPayments.map((row){
        final item=Map<String,Object?>.from(row);
        final debit=(item['month_debit_minor'] as num).round();
        final returns=(item['month_returns_minor'] as num).round();
        final paid=(item['month_paid_to_date_minor'] as num).round();
        item['month_remaining_minor']=debit-returns-paid;
        return item;
      }).toList();
      customerPayments=customerPaymentRows.fold<int>(0,(sum,row)=>sum+(row['amount_minor'] as num).round());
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
      damagedWrittenOffQty=await _sumDouble(database,"""
        SELECT COALESCE(SUM(quantity_base),0) FROM hr_inventory_condition_events
        WHERE action='write_off' AND condition_type='damaged'
          AND substr(COALESCE(approved_at,created_at),1,10)=?
      """,[day]);
      expiredWrittenOffQty=await _sumDouble(database,"""
        SELECT COALESCE(SUM(quantity_base),0) FROM hr_inventory_condition_events
        WHERE action='write_off' AND condition_type='expired'
          AND substr(COALESCE(approved_at,created_at),1,10)=?
      """,[day]);
      wasteWrittenOffQty=await _sumDouble(database,"""
        SELECT COALESCE(SUM(quantity_base),0) FROM hr_inventory_condition_events
        WHERE action='write_off' AND condition_type='waste'
          AND substr(COALESCE(approved_at,created_at),1,10)=?
      """,[day]);
      inventoryWriteOffCost=await _sum(database,"""
        SELECT COALESCE(SUM(jl.debit_minor),0)
        FROM accounting_journal_lines jl
        JOIN accounting_journals j ON j.id=jl.journal_id
        WHERE jl.account_code='5300' AND j.status='posted'
          AND j.source_type='inventory_write_off' AND j.entry_date=?
      """,[day]);
      expiredRemainingQty=await _sumDouble(database,"""
        SELECT COALESCE(SUM(b.received_quantity_base-COALESCE((
          SELECT SUM(CASE WHEN m.direction='OUT' THEN a.quantity_base
            WHEN m.direction='IN' AND d.kind IN ('return_in','adjustment') THEN -a.quantity_base
            ELSE 0 END)
          FROM stock_movement_allocations a
          JOIN stock_movements m ON m.id=a.stock_movement_id
          JOIN documents d ON d.id=m.document_id
          WHERE a.batch_id=b.id AND d.status='approved'
            AND substr(COALESCE(d.approved_at,d.created_at),1,10)<=?
        ),0)),0)
        FROM stock_batches b
        JOIN documents bd ON bd.id=b.receipt_document_id
        WHERE b.expiry_date IS NOT NULL AND b.expiry_date<?
          AND bd.status='approved'
          AND substr(COALESCE(bd.approved_at,bd.created_at),1,10)<=?
      """,[day,day,day]);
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
      netProfit=grossProfit-operatingExpenses-salaryPayments-inventoryWriteOffCost;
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


  DateTime rangeStart=DateTime.now();
  DateTime rangeEnd=DateTime.now();
  bool stockReportLoading=false;
  bool stockReportLoaded=false;
  String? stockReportLoadedFrom;
  String? stockReportLoadedUntil;
  bool stockReportPrinting=false;
  bool dailyReportPrinting=false;
  List<Map<String,Object?>> stockMovementRows=[];

  String dateKey(DateTime value)=>'${value.year.toString().padLeft(4,'0')}-${value.month.toString().padLeft(2,'0')}-${value.day.toString().padLeft(2,'0')}';
  String get rangeFrom=>dateKey(rangeStart);
  String get rangeUntil=>dateKey(rangeEnd);

  Future<void> loadStockMovementReport({bool force=false}) async {
    if(stockReportLoading)return;
    if(!force && stockReportLoaded && stockReportLoadedFrom==rangeFrom && stockReportLoadedUntil==rangeUntil)return;
    if(mounted)setState(()=>stockReportLoading=true);
    try {
      final database=await db.database;
      final rows=await database.rawQuery("""
        WITH bounds AS (SELECT ? AS from_day, ? AS to_day),
        movement_cost AS (
          SELECT m.id,m.product_id,m.direction,m.quantity_base,d.kind,d.document_type,d.party_type,
            substr(COALESCE(d.approved_at,d.created_at),1,10) AS movement_day,
            l.base_quantity,l.entered_quantity,l.factor_to_base_snapshot,l.unit_price_minor,
            COALESCE(SUM(a.quantity_base*rl.unit_price_minor/NULLIF(rl.factor_to_base_snapshot,0)),0) AS allocated_cost
          FROM stock_movements m
          JOIN documents d ON d.id=m.document_id
          JOIN document_lines l ON l.id=m.document_line_id
          LEFT JOIN stock_movement_allocations a ON a.stock_movement_id=m.id
          LEFT JOIN stock_batches b ON b.id=a.batch_id
          LEFT JOIN document_lines rl ON rl.id=b.receipt_document_line_id
          WHERE d.status='approved'
            AND substr(COALESCE(d.approved_at,d.created_at),1,10)<=(SELECT to_day FROM bounds)
          GROUP BY m.id
        ),
        movement_totals AS (
          SELECT x.product_id,
            SUM(CASE WHEN x.movement_day<(SELECT from_day FROM bounds)
              THEN CASE WHEN x.direction='IN' THEN x.quantity_base ELSE -x.quantity_base END ELSE 0 END) opening_base,
            SUM(CASE WHEN x.direction='IN' THEN x.quantity_base ELSE -x.quantity_base END) closing_base,
            SUM(CASE WHEN x.kind='receipt' AND COALESCE(x.document_type,'standard')<>'opening_stock'
              AND x.movement_day BETWEEN (SELECT from_day FROM bounds) AND (SELECT to_day FROM bounds)
              THEN x.quantity_base ELSE 0 END) received_base,
            SUM(CASE WHEN x.kind='receipt' AND COALESCE(x.document_type,'standard')<>'opening_stock'
              AND x.movement_day BETWEEN (SELECT from_day FROM bounds) AND (SELECT to_day FROM bounds)
              THEN x.base_quantity*x.unit_price_minor/NULLIF(x.factor_to_base_snapshot,0) ELSE 0 END) received_cost,
            SUM(CASE WHEN x.kind='issue' AND COALESCE(x.document_type,'standard')='standard'
              AND x.direction='OUT' AND x.movement_day BETWEEN (SELECT from_day FROM bounds) AND (SELECT to_day FROM bounds)
              THEN x.quantity_base ELSE 0 END) issued_base,
            SUM(CASE WHEN x.kind='issue' AND COALESCE(x.document_type,'standard')='standard'
              AND x.direction='OUT' AND x.movement_day BETWEEN (SELECT from_day FROM bounds) AND (SELECT to_day FROM bounds)
              THEN x.allocated_cost ELSE 0 END) issued_cost,
            SUM(CASE
              WHEN x.movement_day BETWEEN (SELECT from_day FROM bounds) AND (SELECT to_day FROM bounds)
                AND x.kind='issue' AND x.document_type='sale' AND x.direction='OUT' THEN x.quantity_base
              WHEN x.movement_day BETWEEN (SELECT from_day FROM bounds) AND (SELECT to_day FROM bounds)
                AND x.kind='return_in' AND x.party_type='customer' AND x.direction='IN' THEN -x.quantity_base
              ELSE 0 END) sold_base,
            SUM(CASE
              WHEN x.movement_day BETWEEN (SELECT from_day FROM bounds) AND (SELECT to_day FROM bounds)
                AND x.kind='issue' AND x.document_type='sale' AND x.direction='OUT' THEN x.allocated_cost
              WHEN x.movement_day BETWEEN (SELECT from_day FROM bounds) AND (SELECT to_day FROM bounds)
                AND x.kind='return_in' AND x.party_type='customer' AND x.direction='IN' THEN -x.allocated_cost
              ELSE 0 END) sold_cost,
            SUM(CASE
              WHEN x.movement_day BETWEEN (SELECT from_day FROM bounds) AND (SELECT to_day FROM bounds)
                AND x.kind='issue' AND x.document_type='sale' THEN x.entered_quantity*x.unit_price_minor
              WHEN x.movement_day BETWEEN (SELECT from_day FROM bounds) AND (SELECT to_day FROM bounds)
                AND x.kind='return_in' AND x.party_type='customer' THEN -x.entered_quantity*x.unit_price_minor
              ELSE 0 END) sales_value
          FROM movement_cost x
          WHERE x.movement_day BETWEEN (SELECT from_day FROM bounds) AND (SELECT to_day FROM bounds)
             OR x.movement_day<(SELECT from_day FROM bounds)
          GROUP BY x.product_id
        ),
        remaining_by_product AS (
          SELECT b.product_id,
            SUM(MAX(0,b.received_quantity_base-COALESCE((
              SELECT SUM(CASE
                WHEN am.direction='OUT' THEN aa.quantity_base
                WHEN am.direction='IN' AND ad.kind IN ('return_in','adjustment') THEN -aa.quantity_base
                ELSE 0 END)
              FROM stock_movement_allocations aa
              JOIN stock_movements am ON am.id=aa.stock_movement_id
              JOIN documents ad ON ad.id=am.document_id
              WHERE aa.batch_id=b.id AND ad.status='approved'
                AND substr(COALESCE(ad.approved_at,ad.created_at),1,10)<=(SELECT to_day FROM bounds)
            ),0))*bl.unit_price_minor/NULLIF(bl.factor_to_base_snapshot,0)) remaining_value
          FROM stock_batches b
          JOIN documents bd ON bd.id=b.receipt_document_id AND bd.status='approved'
          JOIN document_lines bl ON bl.id=b.receipt_document_line_id
          WHERE substr(COALESCE(bd.approved_at,bd.created_at),1,10)<=(SELECT to_day FROM bounds)
          GROUP BY b.product_id
        )
        SELECT p.id,p.code,p.name,p.base_unit_name,
          COALESCE(t.opening_base,0) opening_base,
          COALESCE(t.closing_base,0) closing_base,
          COALESCE(t.received_base,0) received_base,
          COALESCE(t.received_cost,0) received_cost,
          COALESCE(t.issued_base,0) issued_base,
          COALESCE(t.issued_cost,0) issued_cost,
          COALESCE(t.sold_base,0) sold_base,
          COALESCE(t.sold_cost,0) sold_cost,
          COALESCE(t.sales_value,0) sales_value,
          COALESCE(r.remaining_value,0) remaining_value
        FROM products p
        LEFT JOIN movement_totals t ON t.product_id=p.id
        LEFT JOIN remaining_by_product r ON r.product_id=p.id
        WHERE p.approval_status='approved'
          AND (ABS(COALESCE(t.opening_base,0))>0.000001
            OR ABS(COALESCE(t.closing_base,0))>0.000001
            OR ABS(COALESCE(t.received_base,0))>0.000001
            OR ABS(COALESCE(t.issued_base,0))>0.000001
            OR ABS(COALESCE(t.sold_base,0))>0.000001
            OR ABS(COALESCE(r.remaining_value,0))>0.000001)
        ORDER BY p.name COLLATE NOCASE
      """,[rangeFrom,rangeUntil]);
      stockMovementRows=rows;
      stockReportLoaded=true;
      stockReportLoadedFrom=rangeFrom;
      stockReportLoadedUntil=rangeUntil;
    } catch(e) {
      stockReportLoaded=false;
      if(mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(e.toString())));
    } finally {
      if(mounted)setState(()=>stockReportLoading=false);
    }
  }

  Future<void> chooseStockRange({required bool start}) async {
    final picked=await showDatePicker(
      context:context,
      initialDate:start?rangeStart:rangeEnd,
      firstDate:DateTime(2000),
      lastDate:DateTime.now(),
    );
    if(picked==null)return;
    setState((){
      if(start){
        rangeStart=picked;
        if(rangeEnd.isBefore(rangeStart))rangeEnd=rangeStart;
      } else {
        rangeEnd=picked;
        if(rangeStart.isAfter(rangeEnd))rangeStart=rangeEnd;
      }
    });
    await loadStockMovementReport(force:true);
  }

  String quantityText(Object? value) {
    final n=(value as num?)?.toDouble()??0;
    return n.toStringAsFixed(n==n.roundToDouble()?0:3);
  }

  num _stockNum(Map<String,Object?> row,String key)=>(row[key] as num?)??0;
  num _stockTotal(String key)=>stockMovementRows.fold<num>(0,(sum,row)=>sum+_stockNum(row,key));
  String moneyText(num value)=>'${(value/1000).toStringAsFixed(3)} ${widget.currencyCode}';
  String unitCost(Map<String,Object?> row,String costKey,String qtyKey){
    final qty=_stockNum(row,qtyKey);
    return qty<=0?'—':moneyText(_stockNum(row,costKey)/qty);
  }

  Future<Uint8List> _buildStockMovementPdf() async {
    await NaeemPdfFonts.load();
    final profile=await db.companyProfile();
    final pdf=pw.Document(theme:pw.ThemeData.withFont(base:NaeemPdfFonts.regular!,bold:NaeemPdfFonts.bold!));
    final direction=ar?pw.TextDirection.rtl:pw.TextDirection.ltr;
    final headers=[
      tr('الصنف','Product','Produit'),
      tr('الوحدة','Unit','Unité'),
      tr('المورّد كمية','Received qty','Qté reçue'),
      tr('شراء الوحدة','Unit cost','Coût unitaire'),
      tr('قيمة التوريد','Receipt value','Valeur reçue'),
      tr('المتبقي كمية','Remaining qty','Qté restante'),
      tr('شراء الوحدة','Unit cost','Coût unitaire'),
      tr('قيمة المتبقي','Stock cost','Valeur du stock'),
      tr('المنصرف كمية','Issued qty','Qté sortie'),
      tr('شراء الوحدة','Unit cost','Coût unitaire'),
      tr('تكلفة المنصرف','Issue cost','Coût des sorties'),
      tr('المبيعات كمية','Sold qty','Qté vendue'),
      tr('تكلفة الوحدة','Unit cost','Coût unitaire'),
      tr('سعر البيع','Sale price','Prix de vente'),
      tr('قيمة المبيعات','Sales value','Valeur des ventes'),
      tr('الربح','Profit','Bénéfice'),
    ];
    final data=stockMovementRows.map((r)=>[
      '${r['name']??''}${r['code']==null?'':' (${r['code']})'}',
      '${r['base_unit_name']??''}',
      quantityText(r['received_base']),
      unitCost(r,'received_cost','received_base'),
      moneyText(_stockNum(r,'received_cost')),
      quantityText(r['closing_base']),
      unitCost(r,'remaining_value','closing_base'),
      moneyText(_stockNum(r,'remaining_value')),
      quantityText(r['issued_base']),
      unitCost(r,'issued_cost','issued_base'),
      moneyText(_stockNum(r,'issued_cost')),
      quantityText(r['sold_base']),
      unitCost(r,'sold_cost','sold_base'),
      unitCost(r,'sales_value','sold_base'),
      moneyText(_stockNum(r,'sales_value')),
      moneyText(_stockNum(r,'sales_value')-_stockNum(r,'sold_cost')),
    ]).toList();
    final totalReceivedQty=_stockTotal('received_base');
    final totalReceivedCost=_stockTotal('received_cost');
    final totalRemainingQty=_stockTotal('closing_base');
    final totalRemainingValue=_stockTotal('remaining_value');
    final totalIssuedQty=_stockTotal('issued_base');
    final totalIssuedCost=_stockTotal('issued_cost');
    final totalSoldQty=_stockTotal('sold_base');
    final totalSoldCost=_stockTotal('sold_cost');
    final totalSalesValue=_stockTotal('sales_value');
    final totalProfit=totalSalesValue-totalSoldCost;
    data.add([
      tr('الإجمالي','TOTAL','TOTAL'),'',
      quantityText(totalReceivedQty),
      totalReceivedQty<=0?'—':moneyText(totalReceivedCost/totalReceivedQty),
      moneyText(totalReceivedCost),
      quantityText(totalRemainingQty),
      totalRemainingQty<=0?'—':moneyText(totalRemainingValue/totalRemainingQty),
      moneyText(totalRemainingValue),
      quantityText(totalIssuedQty),
      totalIssuedQty<=0?'—':moneyText(totalIssuedCost/totalIssuedQty),
      moneyText(totalIssuedCost),
      quantityText(totalSoldQty),
      totalSoldQty<=0?'—':moneyText(totalSoldCost/totalSoldQty),
      totalSoldQty<=0?'—':moneyText(totalSalesValue/totalSoldQty),
      moneyText(totalSalesValue),
      moneyText(totalProfit),
    ]);
    pdf.addPage(pw.MultiPage(
      maxPages:1000,
      pageFormat:PdfPageFormat.a3.landscape,
      margin:const pw.EdgeInsets.all(20),
      footer:(ctx)=>pw.Row(mainAxisAlignment:pw.MainAxisAlignment.spaceBetween,children:[
        NaeemPdfFonts.text('Naeem Ali Saleh · +25377250484 · engnaeemsaleh@gmail.com',style:const pw.TextStyle(fontSize:7)),
        NaeemPdfFonts.text('${tr('صفحة','Page','Page')} ${ctx.pageNumber}/${ctx.pagesCount}',style:const pw.TextStyle(fontSize:7)),
      ]),
      build:(ctx)=>[
        if((profile['company_name']??'').trim().isNotEmpty)
          pw.Center(child:NaeemPdfFonts.text(profile['company_name']!,textDirection:direction,textAlign:pw.TextAlign.center,style:pw.TextStyle(font:NaeemPdfFonts.bold!,fontSize:15))),
        if((profile['company_address']??'').trim().isNotEmpty)
          pw.Center(child:NaeemPdfFonts.text(profile['company_address']!,textDirection:direction,textAlign:pw.TextAlign.center,style:pw.TextStyle(font:NaeemPdfFonts.regular!,fontSize:8))),
        if((profile['company_phone']??'').trim().isNotEmpty)
          pw.Center(child:NaeemPdfFonts.text(profile['company_phone']!,textDirection:direction,textAlign:pw.TextAlign.center,style:pw.TextStyle(font:NaeemPdfFonts.regular!,fontSize:8))),
        if((profile['company_email']??'').trim().isNotEmpty)
          pw.Center(child:NaeemPdfFonts.text(profile['company_email']!,textDirection:pw.TextDirection.ltr,textAlign:pw.TextAlign.center,style:pw.TextStyle(font:NaeemPdfFonts.regular!,fontSize:8))),
        pw.Center(child:NaeemPdfFonts.text(tr('التقرير اليومي للمخزون والتكلفة والمبيعات والأرباح','Daily inventory, cost, sales and profit report','Rapport quotidien du stock, des coûts, des ventes et des bénéfices'),textDirection:direction,style:pw.TextStyle(font:NaeemPdfFonts.bold!,fontSize:13))),
        pw.SizedBox(height:5),
        pw.Directionality(textDirection:direction,child:NaeemPdfFonts.text('${tr('الفترة','Period','Période')}: $rangeFrom — $rangeUntil',style:pw.TextStyle(font:NaeemPdfFonts.regular!,fontSize:9))),
        pw.SizedBox(height:10),
        ...NaeemPdfFonts.tableChunks(
          headers:headers,rows:data,textDirection:direction,rowsPerChunk:16,
          headerStyle:pw.TextStyle(font:NaeemPdfFonts.bold!,fontSize:6.5),
          cellStyle:pw.TextStyle(font:NaeemPdfFonts.regular!,fontSize:6.5),
          headerDecoration:const pw.BoxDecoration(color:PdfColors.grey300),
          cellAlignment:pw.Alignment.center,
          border:pw.TableBorder.all(color:PdfColors.grey400,width:.35),
        ),
        pw.SizedBox(height:8),
        pw.Directionality(textDirection:direction,child:NaeemPdfFonts.text(
          '${tr('ملخص الإجماليات','Totals summary','Résumé des totaux')}: '
          '${tr('قيمة التوريد بالتكلفة','Receipts at cost','Réceptions au coût')}: ${moneyText(totalReceivedCost)}  |  '
          '${tr('قيمة المخزون المتبقي بالتكلفة','Remaining inventory at cost','Stock restant au coût')}: ${moneyText(totalRemainingValue)}  |  '
          '${tr('تكلفة المنصرف','Issue cost','Coût des sorties')}: ${moneyText(totalIssuedCost)}  |  '
          '${tr('إجمالي المبيعات بسعر البيع','Sales at selling price','Ventes au prix de vente')}: ${moneyText(totalSalesValue)}  |  '
          '${tr('ربح المبيعات','Sales profit','Bénéfice des ventes')}: ${moneyText(totalProfit)}',
          style:pw.TextStyle(font:NaeemPdfFonts.bold!,fontSize:8))),
      ],
    ));
    return pdf.save();
  }

  Future<void> printStockMovementReport() async {
    if(stockReportPrinting || stockReportLoading)return;
    if(mounted)setState(()=>stockReportPrinting=true);
    try {
      if(!stockReportLoaded || stockReportLoadedFrom!=rangeFrom || stockReportLoadedUntil!=rangeUntil){
        await loadStockMovementReport(force:true);
      }
      if(!stockReportLoaded) return;
      await Future<void>.delayed(Duration.zero);
      final bytes=await _buildStockMovementPdf();
      await Printing.layoutPdf(name:'inventory-profit-report-$rangeFrom-$rangeUntil.pdf',onLayout:(_)=>bytes);
    } catch(e) {
      if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('${tr('تعذر إنشاء تقرير الكميات','Could not create quantity report','Impossible de créer le rapport')}: $e')));
    } finally {
      if(mounted)setState(()=>stockReportPrinting=false);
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
                  child: NaeemPdfFonts.text(label, textAlign: rtl ? pw.TextAlign.right : pw.TextAlign.left, style: style),
                ),
              ),
              pw.SizedBox(width: 8),
              pw.Expanded(
                child: pw.Directionality(
                  textDirection: pw.TextDirection.ltr,
                  child: NaeemPdfFonts.text(value.toString(), textAlign: pw.TextAlign.left, style: style),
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
        tr('مصروف استبعاد الهدر والمنتهي','Inventory write-off expense','Charges de pertes de stock'),inventoryWriteOffCost,
        tr('صافي نتيجة اليوم','Daily net result','Résultat net du jour'),netProfit],
      [tr('ثانياً: المشتريات والموردون','2. Purchases & suppliers','2. Achats et fournisseurs'),
        tr('فواتير المشتريات المعتمدة','Approved purchase invoices','Factures d’achat approuvées'),purchases,
        tr('مرتجعات الموردين','Supplier returns','Retours fournisseurs'),supplierReturns,
        tr('صافي المشتريات','Net purchases','Achats nets'),purchases-supplierReturns,
        tr('دفعات الموردين','Supplier payments','Paiements fournisseurs'),supplierPayments],
      [tr('ثالثاً: تحصيلات العملاء','3. Customer collections','3. Encaissements clients'),
        tr('إجمالي دفعات العملاء المسجلة اليوم','Customer payments recorded today','Paiements clients enregistrés aujourd’hui'),customerPayments],
      [tr('رابعاً: حركة الصندوق','4. Cash movement','4. Mouvements de caisse'),
        tr('رصيد أول اليوم','Opening cash balance','Solde initial'),cashOpening,
        tr('المقبوضات النقدية','Cash received','Encaissements'),cashIn,
        tr('المدفوعات النقدية','Cash paid','Décaissements'),cashOut,
        tr('رصيد آخر اليوم','Closing cash balance','Solde final'),cashClosing],
      [tr('خامساً: تقييم المخزون','5. Inventory valuation','5. Valorisation du stock'),
        tr('قيمة مخزون أول اليوم','Opening inventory value','Valeur du stock initial'),inventoryOpeningValue,
        tr('قيمة مخزون آخر اليوم','Closing inventory value','Valeur du stock final'),inventoryClosingValue,
        tr('عدد المنتجات أول اليوم','Products at opening','Produits à l’ouverture'),inventoryOpeningProducts,
        tr('عدد المنتجات آخر اليوم','Products at closing','Produits à la clôture'),inventoryClosingProducts,
        tr('المنتهي المتبقي حتى نهاية اليوم (وحدة أساسية)','Expired stock remaining at day end (base units)','Stock expiré restant en fin de journée (unités de base)'),expiredRemainingQty.toStringAsFixed(3),
        tr('الهدر والتالف المستبعد اليوم (وحدة أساسية)','Damaged stock written off today (base units)','Stock endommagé sorti aujourd’hui (unités de base)'),damagedWrittenOffQty.toStringAsFixed(3),
        tr('المنتهي المستبعد اليوم (وحدة أساسية)','Expired stock written off today (base units)','Stock expiré sorti aujourd’hui (unités de base)'),expiredWrittenOffQty.toStringAsFixed(3),
        tr('الهدر المستبعد اليوم (وحدة أساسية)','Waste written off today (base units)','Gaspillage sorti aujourd’hui (unités de base)'),wasteWrittenOffQty.toStringAsFixed(3)],
    ];
    pdf.addPage(pw.MultiPage(
      maxPages:1000,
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
                  child: NaeemPdfFonts.text(rtl ? 'المطوّر' : 'Developer', style: const pw.TextStyle(fontSize: 8)),
                ),
                NaeemPdfFonts.text('Naeem Ali Saleh', style: const pw.TextStyle(fontSize: 7)),
                NaeemPdfFonts.text('+25377250484 | engnaeemsaleh@gmail.com', style: const pw.TextStyle(fontSize: 7)),
              ],
            ),
            pw.Row(children: [
              pw.Directionality(
                textDirection: direction,
                child: NaeemPdfFonts.text(tr('صفحة','Page','Page'), style: const pw.TextStyle(fontSize: 7)),
              ),
              pw.SizedBox(width: 4),
              NaeemPdfFonts.text('${context.pageNumber}/${context.pagesCount}', style: const pw.TextStyle(fontSize: 7)),
            ]),
          ],
        ),
      ),
      build: (context) => [
        if ((profile['company_name'] ?? '').trim().isNotEmpty)
          pw.Center(child: NaeemPdfFonts.text(profile['company_name']!,textDirection:direction,style: pw.TextStyle(font: NaeemPdfFonts.bold!, fontSize: 17))),
        if ((profile['company_address'] ?? '').trim().isNotEmpty)
          pw.Center(child: NaeemPdfFonts.text(profile['company_address']!,textDirection:direction,style: pw.TextStyle(font: NaeemPdfFonts.regular!, fontSize: 8))),
        if ((profile['company_phone'] ?? '').trim().isNotEmpty)
          pw.Center(child: NaeemPdfFonts.text(profile['company_phone']!,textDirection:direction,style: pw.TextStyle(font: NaeemPdfFonts.regular!, fontSize: 8))),
        pw.SizedBox(height: 10),
        pw.Center(child: NaeemPdfFonts.text(title,textDirection:direction,style: pw.TextStyle(font: NaeemPdfFonts.bold!, fontSize: 15))),
        pw.SizedBox(height: 5),
        line(tr('تاريخ التقرير','Report date','Date du rapport'), day),
        pw.SizedBox(height: 10),
        for (final section in sections) ...[
          NaeemPdfFonts.text(section.first.toString(),textDirection:direction,style: pw.TextStyle(font: NaeemPdfFonts.bold!, fontSize: 11)),
          pw.SizedBox(height: 4),
          for (var i = 1; i + 1 < section.length; i += 2)
            line(section[i].toString(), section[i+1], bold: i == section.length - 2),
          pw.SizedBox(height: 9),
        ],
        if(customerPaymentRows.isNotEmpty)...[
          NaeemPdfFonts.text(tr('تفاصيل تحصيلات العملاء','Customer collection details','Détails des encaissements clients'),textDirection:direction,style:pw.TextStyle(font: NaeemPdfFonts.bold!,fontSize:11)),
          pw.SizedBox(height:4),
          for(final payment in customerPaymentRows)...[
            line('${payment['customer_name']} · ${payment['payment_date']}',money((payment['amount_minor'] as num).round())),
            if(payment['applies_to_month']!=null)
              line('${tr('مدين شهر','Debt for month','Dette du mois')} ${monthLabel(payment['applies_to_month'] as String)} – ${tr('نهاية الشهر','month end','fin du mois')}',money((payment['month_debit_minor'] as num).round())),
            if(payment['applies_to_month']!=null)
              line('${tr('المتبقي من مديونية','Remaining debt','Dette restante')} ${monthLabel(payment['applies_to_month'] as String)}',money((payment['month_remaining_minor'] as num).round())),
            line(tr('البيان','Description','Description'),(payment['notes'] as String?)?.trim().isNotEmpty==true?payment['notes']!:'—'),
          ],
          pw.SizedBox(height:8),
        ],
      ],
    ));
    return pdf.save();
  }

  Future<void> _printDailyReport() async {
    if(dailyReportPrinting)return;
    if(mounted)setState(()=>dailyReportPrinting=true);
    try {
      await Future<void>.delayed(Duration.zero);
      final bytes = await _buildDailyReportPdf();
      await Printing.layoutPdf(
        name: 'daily-financial-report-$day.pdf',
        onLayout: (_) async => bytes,
      );
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${tr('تعذر إنشاء التقرير','Could not create report','Impossible de créer le rapport')}: $e')),
      );
    } finally {
      if(mounted)setState(()=>dailyReportPrinting=false);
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
        IconButton(onPressed:loading||dailyReportPrinting?null:_printDailyReport,icon:dailyReportPrinting?const SizedBox(width:18,height:18,child:CircularProgressIndicator(strokeWidth:2)):const Icon(Icons.print),tooltip:tr('طباعة التقرير','Print report','Imprimer le rapport')),
      ]),
      body:loading?const Center(child:CircularProgressIndicator()):RefreshIndicator(
        onRefresh:refresh,child:ListView(padding:const EdgeInsets.all(12),children:[
          Card(child:ListTile(
            leading:const Icon(Icons.event),
            title:Text(tr('تاريخ التقرير','Report date','Date du rapport')),
            subtitle:Text(day),
            trailing:TextButton(onPressed:chooseDate,child:Text(tr('تغيير','Change','Modifier'))),
          )),
          Card(
            child: ListTile(
              leading: const Icon(Icons.account_balance),
              title: Text(tr('التقرير المالي الشامل','Financial position report','Rapport financier complet')),
              subtitle: Text(tr(
                'حركة المبيعات والتحصيلات والمشتريات والسداد، مع أرصدة المدينين والدائنين المتراكمة حتى نهاية الفترة.',
                'Sales, collections, purchases and payments during a period, plus cumulative receivable and payable balances at period end.',
                'Ventes, encaissements, achats et paiements de la période, avec les soldes cumulés des créances et dettes.',
              )),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(context, MaterialPageRoute(
                builder: (_) => FinancialPositionReportScreen(
                  language: widget.language,
                  currencyCode: widget.currencyCode,
                ),
              )),
            ),
          ),
          Card(
            child:Padding(
              padding:const EdgeInsets.all(12),
              child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
                Text(tr('تقرير كميات المخزون حسب اليوم أو الفترة','Stock quantities by day or period','Quantités de stock par jour ou période'),style:Theme.of(context).textTheme.titleMedium),
                const SizedBox(height:8),
                Wrap(spacing:8,runSpacing:8,children:[
                  OutlinedButton.icon(onPressed:()=>chooseStockRange(start:true),icon:const Icon(Icons.calendar_today),label:Text('${tr('من','From','Du')}: $rangeFrom')),
                  OutlinedButton.icon(onPressed:()=>chooseStockRange(start:false),icon:const Icon(Icons.event),label:Text('${tr('إلى','To','Au')}: $rangeUntil')),
                  TextButton(onPressed:()async{final now=DateTime.now();setState((){rangeStart=now;rangeEnd=now;});await loadStockMovementReport(force:true);},child:Text(tr('اليوم','Today','Aujourd’hui'))),
                ]),
                const SizedBox(height:6),
                if(stockReportLoading) const LinearProgressIndicator()
                else Text(stockReportLoaded
                  ? '${tr('عدد الأصناف في التقرير','Products in report','Produits dans le rapport')}: ${stockMovementRows.length}'
                  : tr('لم يُحمّل تقرير حركة المخزون بعد','Stock movement report has not been loaded yet','Le rapport des mouvements de stock n’a pas encore été chargé')),
                const SizedBox(height:8),
                Wrap(spacing:8,runSpacing:8,children:[
                  OutlinedButton.icon(
                    onPressed:stockReportLoading||stockReportPrinting?null:()=>loadStockMovementReport(force:true),
                    icon:const Icon(Icons.refresh),
                    label:Text(tr('تحميل / تحديث التقرير','Load / refresh report','Charger / actualiser le rapport')),
                  ),
                  FilledButton.icon(
                    onPressed:stockReportLoading||stockReportPrinting?null:printStockMovementReport,
                    icon:stockReportPrinting?const SizedBox(width:18,height:18,child:CircularProgressIndicator(strokeWidth:2)):const Icon(Icons.print),
                    label:Text(tr('طباعة تقرير المخزون والأرباح','Print inventory and profit report','Imprimer le rapport du stock et des bénéfices')),
                  ),
                ]),
                if(!stockReportLoading && stockMovementRows.isNotEmpty)
                  ...stockMovementRows.take(8).map((r)=>ListTile(
                    dense:true,
                    title:Text('${r['name']??''}'),
                    subtitle:Text(
                      '${tr('المورّد','Received','Reçu')}: ${quantityText(r['received_base'])} · ${tr('تكلفة التوريد','Receipt cost','Coût reçu')}: ${moneyText(_stockNum(r,'received_cost'))}\\n'
                      '${tr('المتبقي','Remaining','Restant')}: ${quantityText(r['closing_base'])} · ${tr('قيمته شراءً','Stock cost','Coût du stock')}: ${moneyText(_stockNum(r,'remaining_value'))}\\n'
                      '${tr('المنصرف','Issued','Sorti')}: ${quantityText(r['issued_base'])} · ${tr('تكلفته','Issue cost','Coût des sorties')}: ${moneyText(_stockNum(r,'issued_cost'))}\\n'
                      '${tr('المبيعات','Sales','Ventes')}: ${quantityText(r['sold_base'])} · ${tr('بسعر البيع','Sales value','Valeur des ventes')}: ${moneyText(_stockNum(r,'sales_value'))} · ${tr('الربح','Profit','Bénéfice')}: ${moneyText(_stockNum(r,'sales_value')-_stockNum(r,'sold_cost'))}',
                    ),
                    trailing:Text('${tr('شراء الوحدة','Unit cost','Coût unitaire')}: ${unitCost(r,'remaining_value','closing_base')}',style:const TextStyle(fontWeight:FontWeight.bold)),
                  )),
              ]),
            ),
          ),
          Text(tr('أولاً: نتيجة النشاط','1. Operating result','1. Résultat de l’activité'),style:Theme.of(context).textTheme.titleMedium),
          metric(tr('إجمالي المبيعات المعتمدة','Approved sales','Ventes approuvées'),sales,Icons.point_of_sale),
          metric(tr('مرتجعات العملاء','Customer returns','Retours clients'),customerReturns,Icons.assignment_return),
          metric(tr('صافي المبيعات','Net sales','Ventes nettes'),sales-customerReturns,Icons.receipt_long),
          metric(tr('تكلفة البضاعة المباعة FIFO','Cost of goods sold (FIFO)','Coût des ventes FIFO'),cogs,Icons.inventory_2),
          metric(tr('مجمل الربح','Gross profit','Marge brute'),grossProfit,Icons.trending_up),
          metric(tr('المصروفات التشغيلية','Operating expenses','Charges d’exploitation'),operatingExpenses,Icons.money_off),
          metric(tr('الرواتب المدفوعة','Payroll paid','Salaires payés'),salaryPayments,Icons.badge_outlined),
          metric(tr('مصروف استبعاد الهدر والمنتهي','Inventory write-off expense','Charges de pertes de stock'),inventoryWriteOffCost,Icons.delete_sweep_outlined),
          Card(child:ListTile(
            leading:const Icon(Icons.event_busy_outlined),
            title:Text(tr('المنتهي المتبقي حتى نهاية اليوم','Expired stock remaining at day end','Stock expiré restant en fin de journée')),
            trailing:Text(expiredRemainingQty.toStringAsFixed(3)),
          )),
          Card(child:ListTile(
            leading:const Icon(Icons.delete_outline),
            title:Text(tr('إجمالي الهدر والتالف والمنتهي المستبعد اليوم','Damaged and expired stock written off today','Stock endommagé et expiré sorti aujourd’hui')),
            trailing:Text((damagedWrittenOffQty+expiredWrittenOffQty+wasteWrittenOffQty).toStringAsFixed(3)),
          )),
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
          Text(tr('ثالثاً: تحصيلات العملاء حسب الشهر','3. Customer collections by month','3. Encaissements clients par mois'),style:Theme.of(context).textTheme.titleMedium),
          metric(tr('إجمالي دفعات العملاء المسجلة اليوم','Customer payments recorded today','Paiements clients enregistrés aujourd’hui'),customerPayments,Icons.payments_outlined),
          DropdownButtonFormField<int?>(
            value:selectedCustomerId,
            decoration:InputDecoration(labelText:tr('تصفية حسب العميل','Filter by customer','Filtrer par client')),
            items:[
              DropdownMenuItem<int?>(value:null,child:Text(tr('جميع العملاء','All customers','Tous les clients'))),
              ...customers.map((customer)=>DropdownMenuItem<int?>(
                value:(customer['id'] as num).toInt(),child:Text('${customer['name']}'),
              )),
            ],
            onChanged:(value)async{setState(()=>selectedCustomerId=value);await refresh();},
          ),
          if(customerPaymentRows.isEmpty)
            Padding(padding:const EdgeInsets.all(12),child:Text(tr('لا توجد دفعات عملاء في هذا اليوم','No customer payments on this day','Aucun paiement client ce jour'))),
          ...customerPaymentRows.map((payment){
            final month=payment['applies_to_month'] as String?;
            final monthTitle=month==null
              ?tr('الشهر غير محدد','Month not specified','Mois non précisé')
              :'${tr('مدين شهر','Debt for month','Dette du mois')} ${monthLabel(month)} – ${tr('نهاية الشهر','month end','fin du mois')}';
            final details=month==null
              ?'${tr('المدفوع اليوم','Paid today','Payé aujourd’hui')}: ${money((payment['amount_minor'] as num).round())}\n${tr('لا يمكن إسناد الدفعة إلى مديونية شهرية دون تحديد الشهر','This payment is not assigned to a monthly debt until a month is selected','Ce paiement ne peut être affecté à une dette mensuelle sans mois')}'
              :'${tr('مدين شهر','Debt for month','Dette du mois')} ${monthLabel(month)} – ${tr('نهاية الشهر','month end','fin du mois')}: ${money((payment['month_debit_minor'] as num).round())}\n'
               '${tr('المدفوع اليوم','Paid today','Payé aujourd’hui')}: ${money((payment['amount_minor'] as num).round())}\n'
               '${tr('إجمالي المدفوع لهذا الشهر حتى اليوم','Total paid for this month through today','Total payé pour ce mois à ce jour')}: ${money((payment['month_paid_to_date_minor'] as num).round())}\n'
               '${tr('المتبقي من مديونية الشهر','Remaining debt for month','Dette restante du mois')} ${monthLabel(month)}: ${money((payment['month_remaining_minor'] as num).round())}';
            return Card(child:ListTile(
              leading:const Icon(Icons.person_outline),
              title:Text('${payment['customer_name']} · $monthTitle'),
              subtitle:Text('$details\n${tr('تاريخ الدفع','Payment date','Date du paiement')}: ${payment['payment_date']}\n${tr('البيان','Description','Description')}: ${(payment['notes'] as String?)?.trim().isNotEmpty==true?payment['notes']:'—'}'),
              isThreeLine:true,
            ));
          }),
          const SizedBox(height:10),
          Text(tr('رابعاً: حركة الصندوق','4. Cash movement','4. Mouvements de caisse'),style:Theme.of(context).textTheme.titleMedium),
          metric(tr('رصيد أول اليوم','Opening cash balance','Solde initial de caisse'),cashOpening,Icons.account_balance_wallet),
          metric(tr('المقبوضات النقدية','Cash received','Encaissements'),cashIn,Icons.south_west),
          metric(tr('المدفوعات النقدية','Cash paid','Décaissements'),cashOut,Icons.north_east),
          metric(tr('رصيد آخر اليوم','Closing cash balance','Solde final de caisse'),cashClosing,Icons.wallet),
          const SizedBox(height:10),
          Text(tr('خامساً: تقييم المخزون بالتكلفة','5. Inventory valuation at cost','5. Valorisation du stock au coût'),style:Theme.of(context).textTheme.titleMedium),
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
