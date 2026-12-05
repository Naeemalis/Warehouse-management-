import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';
import 'data/wms_database.dart';
import 'daily_financial_report_screen.dart';

/// Cashbox dashboard. Cash movements are append-only and stored in the local SQLite ledger.
/// Daily sales and COGS are calculated from approved sale invoices and FIFO batch allocations.
class CashboxScreen extends StatefulWidget {
  const CashboxScreen({super.key, required this.language, required this.currencyCode});
  final String language;
  final String currencyCode;
  @override
  State<CashboxScreen> createState() => _CashboxScreenState();
}

class _CashboxScreenState extends State<CashboxScreen> {
  final WmsDatabase db = WmsDatabase.instance;
  bool loading = true;
  List<Map<String,Object?>> transactions = [];
  int cashIn = 0, cashOut = 0, opening = 0, sales = 0, returns = 0, cost = 0;
  bool get ar => widget.language == 'ar';
  String tr(String a,String e,String f)=>ar?a:(widget.language=='fr'?f:e);
  String money(num value) => '${(value/1000).toStringAsFixed(3)} ${widget.currencyCode}';

  String get today {
    final n=DateTime.now();
    return '${n.year.toString().padLeft(4,'0')}-${n.month.toString().padLeft(2,'0')}-${n.day.toString().padLeft(2,'0')}';
  }

  @override void initState(){super.initState();refresh();}

  Future<void> refresh() async {
    setState(()=>loading=true);
    final database=await db.database;
    final settings=await database.query('app_settings',columns:['setting_value'],where:'setting_key=?',whereArgs:['cashbox_opening_balance_minor'],limit:1);
    final seedBalance=settings.isEmpty?0:int.tryParse(settings.first['setting_value'] as String)??0;
    final priorRows=await database.rawQuery("""
      SELECT COALESCE(SUM(CASE WHEN direction='IN' THEN amount_minor ELSE -amount_minor END),0) balance
      FROM cashbox_transactions WHERE substr(created_at,1,10)<?
    """,[today]);
    final openingValue=seedBalance+(priorRows.first['balance'] as num).round();
    final rows=await database.rawQuery("""
      SELECT COALESCE(SUM(CASE WHEN direction='IN' THEN amount_minor ELSE 0 END),0) cash_in,
             COALESCE(SUM(CASE WHEN direction='OUT' THEN amount_minor ELSE 0 END),0) cash_out
      FROM cashbox_transactions WHERE substr(created_at,1,10)=?
    """,[today]);
    final tx=await database.query('cashbox_transactions',where:'substr(created_at,1,10)=?',whereArgs:[today],orderBy:'created_at DESC,id DESC');
    final salesRows=await database.rawQuery("""
      SELECT COALESCE(SUM(l.entered_quantity*l.unit_price_minor),0) total
      FROM documents d JOIN document_lines l ON l.document_id=d.id
      WHERE d.kind='issue' AND d.document_type='sale' AND d.status='approved'
        AND substr(COALESCE(d.approved_at,d.created_at),1,10)=?
    """,[today]);
    final returnRows=await database.rawQuery("""
      SELECT COALESCE(SUM(l.entered_quantity*l.unit_price_minor),0) total
      FROM documents d JOIN document_lines l ON l.document_id=d.id
      WHERE d.kind='return_in' AND d.status='approved'
        AND substr(COALESCE(d.approved_at,d.created_at),1,10)=?
    """,[today]);
    final costRows=await database.rawQuery("""
      SELECT COALESCE(SUM(CASE WHEN m.direction='OUT' THEN 1 ELSE -1 END * a.quantity_base * rl.unit_price_minor / NULLIF(rl.factor_to_base_snapshot,0)),0) total
      FROM stock_movement_allocations a
      JOIN stock_movements m ON m.id=a.stock_movement_id
      JOIN documents d ON d.id=m.document_id
      JOIN stock_batches b ON b.id=a.batch_id
      JOIN document_lines rl ON rl.id=b.receipt_document_line_id
      WHERE ((m.direction='OUT' AND d.kind='issue' AND d.document_type='sale')
          OR (m.direction='IN' AND d.kind='return_in'))
        AND d.status='approved' AND substr(COALESCE(d.approved_at,d.created_at),1,10)=?
    """,[today]);
    if(!mounted)return;
    setState((){
      opening=openingValue;
      cashIn=(rows.first['cash_in'] as num).round();
      cashOut=(rows.first['cash_out'] as num).round();
      transactions=tx;
      sales=(salesRows.first['total'] as num).round();
      returns=(returnRows.first['total'] as num).round();
      cost=(costRows.first['total'] as num).round();
      loading=false;
    });
  }

  Future<void> editOpeningBalance() async {
    final database=await db.database;
    final rows=await database.query('app_settings',columns:['setting_value'],where:'setting_key=?',whereArgs:['cashbox_opening_balance_minor'],limit:1);
    final initial=rows.isEmpty?'0':((int.tryParse((rows.first['setting_value'] as String?) ?? '0')??0)/1000).toStringAsFixed(3);
    final controller=TextEditingController(text:initial);
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:Text(tr('الرصيد الافتتاحي للصندوق','Cashbox opening balance','Solde initial de caisse')),
      content:TextField(controller:controller,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr('المبلغ','Amount','Montant'))),
      actions:[
        TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),
        FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('حفظ','Save','Enregistrer'))),
      ],
    ));
    if(ok==true){
      final amount=double.tryParse(controller.text.trim().replaceAll(',','.'));
      if(amount==null||amount<0){
        if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(tr('أدخل مبلغاً صحيحاً غير سالب','Enter a valid non-negative amount','Saisissez un montant valide non négatif'))));
      }else{
        await database.insert('app_settings',{'setting_key':'cashbox_opening_balance_minor','setting_value':((amount*1000).round()).toString()},conflictAlgorithm:ConflictAlgorithm.replace);
      }
    }
    controller.dispose();
    await refresh();
  }

  Future<void> addMovement({required bool incoming}) async {
    final amount=TextEditingController();
    final description=TextEditingController();
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:Text(incoming?tr('إيداع / مقبوضات','Cash received','Encaissement'):tr('مصروف / مدفوعات','Cash expense','Dépense')),
      content:Column(mainAxisSize:MainAxisSize.min,children:[
        TextField(controller:amount,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr('المبلغ','Amount','Montant'))),
        TextField(controller:description,decoration:InputDecoration(labelText:tr('البيان والسبب','Description / reason','Description / motif'))),
      ]),
      actions:[
        TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),
        FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('حفظ الحركة','Save movement','Enregistrer'))),
      ],
    ));
    if(ok!=true){amount.dispose();description.dispose();return;}
    final parsed=double.tryParse(amount.text.trim().replaceAll(',','.'));
    if(parsed==null||parsed<=0||description.text.trim().isEmpty){
      if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(tr('أدخل مبلغاً صحيحاً وبياناً واضحاً','Enter a valid amount and description','Saisissez un montant valide et une description'))));
      amount.dispose();description.dispose();return;
    }
    final now=DateTime.now().toIso8601String();
    final database=await db.database;
    await database.insert('cashbox_transactions',{
      'transaction_type':incoming?'other':'operating_expense',
      'amount_minor':(parsed*1000).round(),
      'direction':incoming?'IN':'OUT',
      'description':description.text.trim(),
      'created_at':now,
    });
    amount.dispose();description.dispose();
    await refresh();
  }

  @override Widget build(BuildContext context)=>Directionality(
    textDirection:ar?TextDirection.rtl:TextDirection.ltr,
    child:Scaffold(
      appBar:AppBar(title:Text(tr('الصندوق والأرباح اليومية','Cashbox & daily profit','Caisse et résultat quotidien')),actions:[
        IconButton(
          onPressed:()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>DailyFinancialReportScreen(
            language:widget.language,currencyCode:widget.currencyCode,
          ))),
          icon:const Icon(Icons.assessment_outlined),
          tooltip:tr('الإقفال المالي اليومي','Daily financial close','Clôture financière quotidienne'),
        ),
        IconButton(onPressed:editOpeningBalance,icon:const Icon(Icons.tune),tooltip:tr('الرصيد الافتتاحي','Opening balance','Solde initial')),
        IconButton(onPressed:refresh,icon:const Icon(Icons.refresh)),
      ]),
      body:loading?const Center(child:CircularProgressIndicator()):RefreshIndicator(
        onRefresh:refresh,
        child:ListView(padding:const EdgeInsets.all(12),children:[
          Text('${tr('تاريخ التقرير','Report date','Date du rapport')}: $today'),
          const SizedBox(height:8),
          Card(child:Padding(padding:const EdgeInsets.all(14),child:Column(children:[
            _metric(tr('رصيد الصندوق الختامي','Closing cash balance','Solde de caisse'),money(opening+cashIn-cashOut),Icons.account_balance_wallet),
            const Divider(),
            Row(children:[
              Expanded(child:_metric(tr('المقبوضات اليوم','Cash in today','Encaissements'),money(cashIn),Icons.south_west)),
              Expanded(child:_metric(tr('المدفوعات اليوم','Cash out today','Décaissements'),money(cashOut),Icons.north_east)),
            ]),
          ]))),
          Card(child:Padding(padding:const EdgeInsets.all(14),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
            Text(tr('نتيجة المبيعات المعتمدة اليوم','Approved sales result today','Résultat des ventes approuvées'),style:Theme.of(context).textTheme.titleMedium),
            const SizedBox(height:8),
            _metric(tr('إجمالي فواتير البيع','Gross approved sales','Ventes brutes approuvées'),money(sales),Icons.point_of_sale),
            _metric(tr('مرتجعات المبيعات','Sales returns','Retours clients'),money(returns),Icons.assignment_return),
            _metric(tr('صافي المبيعات','Net sales','Ventes nettes'),money(sales-returns),Icons.receipt_long),
            _metric(tr('تكلفة البضاعة المباعة (FIFO)','Cost of goods sold (FIFO)','Coût des marchandises vendues (FIFO)'),money(cost),Icons.inventory_2),
            const Divider(),
            _metric(tr('مجمل ربح المبيعات بعد المرتجعات','Gross profit after returns','Marge brute après retours'),money(sales-returns-cost),Icons.trending_up),
            Text(tr('هذا مجمل الربح بعد مرتجعات البيع المعتمدة وقبل المصروفات التشغيلية؛ لا يمثل رصيد الصندوق ولا صافي الربح النهائي.','This is gross profit after approved sales returns, before operating expenses; it is not the cash balance or final net profit.','Il s’agit de la marge brute après retours approuvés et avant dépenses, pas du solde de caisse ni du résultat net.'),style:Theme.of(context).textTheme.bodySmall),
          ]))),
          Wrap(spacing:8,children:[
            FilledButton.icon(onPressed:()=>addMovement(incoming:true),icon:const Icon(Icons.add),label:Text(tr('تسجيل مقبوض','Record cash in','Enregistrer encaissement'))),
            OutlinedButton.icon(onPressed:()=>addMovement(incoming:false),icon:const Icon(Icons.remove),label:Text(tr('تسجيل مصروف','Record expense','Enregistrer dépense'))),
          ]),
          const SizedBox(height:12),
          Text(tr('حركات الصندوق اليوم','Today’s cash movements','Mouvements de caisse du jour'),style:Theme.of(context).textTheme.titleMedium),
          if(transactions.isEmpty)Text(tr('لا توجد حركات مسجلة اليوم','No cash movements recorded today','Aucun mouvement enregistré aujourd’hui')),
          ...transactions.map((t)=>ListTile(
            leading:Icon(t['direction']=='IN'?Icons.call_received:Icons.call_made,color:t['direction']=='IN'?Colors.green:Colors.red),
            title:Text(t['description'] as String),
            subtitle:Text('${t['transaction_type']} · ${t['created_at']}'),
            trailing:Text('${t['direction']=='IN'?'+':'−'}${money(t['amount_minor'] as num)}'),
          )),
        ]),
      ),
    ),
  );

  Widget _metric(String label,String value,IconData icon)=>Padding(
    padding:const EdgeInsets.symmetric(vertical:4),
    child:Row(children:[Icon(icon,size:20),const SizedBox(width:8),Expanded(child:Text(label)),Text(value,style:const TextStyle(fontWeight:FontWeight.bold))]),
  );
}
