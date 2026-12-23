import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'pdf_fonts.dart';
import 'data/hr_operations.dart';
import 'data/stocktake_operations.dart';
import 'opening_stock_screen.dart';
import 'data/wms_database.dart';

class InventoryStatusScreen extends StatefulWidget {
  const InventoryStatusScreen({super.key,required this.language,required this.user,required this.currencyCode});
  final String language;
  final Map<String,Object?> user;
  final String currencyCode;
  @override
  State<InventoryStatusScreen> createState()=>_InventoryStatusScreenState();
}

class _InventoryStatusScreenState extends State<InventoryStatusScreen>{
  final db=WmsDatabase.instance;
  List<Map<String,Object?>> rows=[];
  List<Map<String,Object?>> sessions=[];
  List<Map<String,Object?>> stocktakeLines=[];
  Map<String,Object?>? stocktakeReview;
  int? selectedSessionId;
  bool loading=true;
  String filter='all';
  bool get ar=>widget.language=='ar';
  String tr(String a,String e,String f)=>ar?a:(widget.language=='fr'?f:e);
  @override void initState(){super.initState();refresh();}
  Future<void> refresh()async{
    setState(()=>loading=true);
    final values=await Future.wait([db.inventoryConditionSummary(),db.stocktakeSessions()]);
    if(!mounted)return;
    setState(() {
      rows=values[0];
      sessions=values[1];
      if(selectedSessionId==null && sessions.isNotEmpty) selectedSessionId=sessions.first['id'] as int;
      loading=false;
    });
    if(selectedSessionId!=null) await _loadStocktakeLines(selectedSessionId!);
  }
  double get totalExpiredStockBase=>rows.fold<double>(0,(sum,p)=>sum+((p['expired_stock_base'] as num?)?.toDouble()??0));
  double get totalWrittenOffBase=>rows.fold<double>(0,(sum,p)=>sum+((p['written_off_base'] as num?)?.toDouble()??0));
  String status(Map<String,Object?> p){
    final qty=(p['stock_base'] as num?)?.toDouble()??0;
    final min=(p['min_stock_base'] as num?)?.toDouble()??0;
    final damaged=(p['damaged_flagged_base'] as num?)?.toDouble()??0;
    final waste=(p['waste_flagged_base'] as num?)?.toDouble()??0;
    final expiry=DateTime.tryParse(p['nearest_expiry_date']?.toString()??'');
    final now=DateTime.now();
    if(expiry!=null && !expiry.isAfter(DateTime(now.year,now.month,now.day)))return 'expired';
    if(expiry!=null && expiry.difference(DateTime(now.year,now.month,now.day)).inDays<=30)return 'near';
    if(qty<=0)return 'empty';
    if(damaged>0)return 'damaged';
    if(waste>0)return 'waste';
    if(min>0 && qty<=min)return 'low';
    final last=DateTime.tryParse(p['last_activity_at']?.toString()??'');
    if(last!=null && now.difference(last).inDays>=30)return 'stagnant';
    return 'good';
  }
  String sessionStatusLabel(String status)=>switch(status){
    'draft'=>tr('مسودة','Draft','Brouillon'),
    'approved'=>tr('معتمدة','Approved','Approuvé'),
    'cancelled'=>tr('ملغاة','Cancelled','Annulé'),
    _=>status,
  };
  String label(String s)=>switch(s){
    'expired'=>tr('منتهي الصلاحية','Expired','Expiré'),
    'near'=>tr('قريب الانتهاء','Near expiry','Bientôt périmé'),
    'empty'=>tr('نافد','Out of stock','Épuisé'),
    'low'=>tr('قريب من النفاد','Low stock','Stock faible'),
    'damaged'=>tr('به كمية تالفة مسجلة','Damaged quantity flagged','Quantité endommagée signalée'),
    'waste'=>tr('به كمية هدر مسجلة','Waste quantity flagged','Quantité gaspillée signalée'),
    'stagnant'=>tr('راكد (30 يوماً بلا حركة)','Stagnant (30 days without movement)','Dormant (30 jours sans mouvement)'),
    _=>tr('طبيعي','Normal','Normal'),
  };
  Future<void> _loadStocktakeLines(int sessionId)async{
    final values=await Future.wait([db.stocktakeLines(sessionId),db.stocktakeAdjustmentReview(sessionId)]);
    if(mounted)setState(() { stocktakeLines=values[0] as List<Map<String,Object?>>; stocktakeReview=values[1] as Map<String,Object?>?; });
  }

  Future<Uint8List> _buildRemainingInventoryPdf() async {
    await NaeemPdfFonts.load();
    final profile = await db.companyProfile();
    final currentRows = await db.inventoryConditionSummary();
    final remainingRows = currentRows.where((p) {
      final quantity = (p['stock_base'] as num?)?.toDouble() ?? 0;
      return quantity > 0.000001;
    }).toList();
    final pdf = pw.Document(theme: pw.ThemeData.withFont(
      base: NaeemPdfFonts.regular!,
      bold: NaeemPdfFonts.bold!,
    ));
    final direction = ar ? pw.TextDirection.rtl : pw.TextDirection.ltr;
    final title = tr('كشف المخزون المتبقي في المستودع',
      'Remaining warehouse inventory report',
      'État du stock restant dans l’entrepôt');
    final headers = <String>[
      tr('الحالة','Status','État'),
      tr('أقرب صلاحية','Nearest expiry','Expiration la plus proche'),
      tr('التالف','Damaged','Endommagé'),
      tr('المنتهي المتبقي','Expired remaining','Stock expiré restant'),
      tr('المستبعد','Written off','Sorti'),
      tr('الصالح للصرف','Available','Disponible'),
      tr('الرصيد المتبقي','Remaining','Restant'),
      tr('الوحدة','Unit','Unité'),
      tr('الصنف','Product','Article'),
    ];
    final data = remainingRows.map((p) {
      final quantity = (p['stock_base'] as num?)?.toDouble() ?? 0;
      final damaged = (p['damaged_flagged_base'] as num?)?.toDouble() ?? 0;
      final expired = (p['expired_stock_base'] as num?)?.toDouble() ?? 0;
      final available = (quantity - damaged - expired).clamp(0.0, quantity);
      final expiry = p['nearest_expiry_date']?.toString() ?? '—';
      return <String>[
        label(status(p)),
        expiry,
        damaged.toStringAsFixed(3),
        ((p['expired_stock_base'] as num?)?.toDouble()??0).toStringAsFixed(3),
        ((p['written_off_base'] as num?)?.toDouble()??0).toStringAsFixed(3),
        available.toStringAsFixed(3),
        quantity.toStringAsFixed(3),
        p['base_unit_name']?.toString() ?? '',
        p['name']?.toString() ?? '',
      ];
    }).toList();
    final now = DateTime.now();
    final printedAt = '${now.year.toString().padLeft(4,'0')}-'
      '${now.month.toString().padLeft(2,'0')}-'
      '${now.day.toString().padLeft(2,'0')} '
      '${now.hour.toString().padLeft(2,'0')}:'
      '${now.minute.toString().padLeft(2,'0')}';
    pdf.addPage(pw.MultiPage(
      maxPages:1000,
      pageFormat: PdfPageFormat.a4.landscape,
      margin: const pw.EdgeInsets.fromLTRB(22, 22, 22, 30),
      header: (context) => pw.Directionality(
        textDirection: direction,
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            if ((profile['company_name'] ?? '').trim().isNotEmpty)
              pw.Center(child: NaeemPdfFonts.text(profile['company_name']!,
                textDirection: direction, textAlign: pw.TextAlign.center,
                style: pw.TextStyle(font: NaeemPdfFonts.bold!, fontSize: 15))),
            if ((profile['company_address'] ?? '').trim().isNotEmpty)
              pw.Center(child: NaeemPdfFonts.text(profile['company_address']!,
                textDirection: direction, textAlign: pw.TextAlign.center,
                style: pw.TextStyle(font: NaeemPdfFonts.regular!, fontSize: 8))),
            if ((profile['company_phone'] ?? '').trim().isNotEmpty)
              pw.Center(child: NaeemPdfFonts.text(profile['company_phone']!,
                textDirection: direction, textAlign: pw.TextAlign.center,
                style: pw.TextStyle(font: NaeemPdfFonts.regular!, fontSize: 8))),
            pw.SizedBox(height: 5),
            pw.Center(child: NaeemPdfFonts.text(title,
              style: pw.TextStyle(font: NaeemPdfFonts.bold!, fontSize: 14))),
            pw.SizedBox(height: 3),
            NaeemPdfFonts.text('${tr('تاريخ الطباعة','Printed at','Imprimé le')}: $printedAt',
              textAlign: ar ? pw.TextAlign.right : pw.TextAlign.left,
              style: pw.TextStyle(font: NaeemPdfFonts.regular!, fontSize: 8)),
            pw.SizedBox(height: 8),
          ],
        ),
      ),
      footer: (context) => pw.Directionality(
        textDirection: pw.TextDirection.ltr,
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              mainAxisSize: pw.MainAxisSize.min,
              children: [
                NaeemPdfFonts.text(ar ? 'المطوّر' : 'Developer', style: const pw.TextStyle(fontSize: 7)),
                NaeemPdfFonts.text('Naeem Ali Saleh', style: const pw.TextStyle(fontSize: 7)),
                NaeemPdfFonts.text('+25377250484 | engnaeemsaleh@gmail.com', style: const pw.TextStyle(fontSize: 7)),
              ],
            ),
            NaeemPdfFonts.text('${tr('صفحة','Page','Page')} ${context.pageNumber}/${context.pagesCount}',
              style: const pw.TextStyle(fontSize: 8)),
          ],
        ),
      ),
      build: (context) => [
        pw.Directionality(
          textDirection: direction,
          child: NaeemPdfFonts.text(
            '${tr('عدد الأصناف ذات الرصيد المتبقي','Products with remaining stock','Articles avec stock restant')}: ${remainingRows.length}',
            style: pw.TextStyle(font: NaeemPdfFonts.bold!, fontSize: 10),
          ),
        ),
        pw.SizedBox(height: 6),
        if (data.isEmpty)
          pw.Center(child: pw.Padding(
            padding: const pw.EdgeInsets.all(24),
            child: NaeemPdfFonts.text(tr('لا توجد أصناف لها رصيد متبقٍ في المخزن',
              'There are no products with remaining stock',
              'Aucun article avec stock restant'),
              style: pw.TextStyle(font: NaeemPdfFonts.regular!, fontSize: 12)),
          ))
        else
          ...NaeemPdfFonts.tableChunks(
            headers:headers,rows:data,textDirection:direction,rowsPerChunk:22,
            headerStyle:pw.TextStyle(font:NaeemPdfFonts.bold!,fontSize:8),
            cellStyle:pw.TextStyle(font:NaeemPdfFonts.regular!,fontSize:7),
            headerDecoration:const pw.BoxDecoration(color:PdfColors.grey300),
            rowDecoration:const pw.BoxDecoration(color:PdfColors.white),
            oddRowDecoration:const pw.BoxDecoration(color:PdfColors.grey100),
            border:pw.TableBorder.all(color:PdfColors.grey500,width:0.4),
            cellAlignment:pw.Alignment.center,headerAlignment:pw.Alignment.center,
            cellPadding:const pw.EdgeInsets.symmetric(horizontal:4,vertical:4),
            columnWidths:{
              0:const pw.FlexColumnWidth(1.5),1:const pw.FlexColumnWidth(1.5),
              2:const pw.FlexColumnWidth(1),3:const pw.FlexColumnWidth(1),
              4:const pw.FlexColumnWidth(1),5:const pw.FlexColumnWidth(1.1),
              6:const pw.FlexColumnWidth(1.1),7:const pw.FlexColumnWidth(1),
              8:const pw.FlexColumnWidth(2.2),
            }),
      ],
    ));
    return pdf.save();
  }

  Future<void> _printRemainingInventory() async {
    try {
      final bytes = await _buildRemainingInventoryPdf();
      await Printing.layoutPdf(
        name: 'remaining-warehouse-inventory.pdf',
        onLayout: (_) async => bytes,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('${tr('تعذرت طباعة كشف المخزون','Could not print inventory report','Impossible d’imprimer le rapport')}: $e'),
        ));
      }
    }
  }

  Future<void> _startStocktake()async{
    try{
      final id=await db.createStocktakeSession(createdBy:(widget.user['id'] as num?)?.toInt()??1);
      setState(()=>selectedSessionId=id);
      await refresh();
      if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(tr('بدأت جلسة جرد جديدة. أدخل الكمية الفعلية لكل صنف.','New stocktake started. Enter the physical count for each item.','Nouvel inventaire commencé. Saisissez le comptage physique de chaque article.'))));
    }catch(e){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(e.toString())));}
  }

  Future<void> _countStocktakeLine(Map<String,Object?> line)async{
    final controller=TextEditingController(text:line['counted_quantity_base']?.toString()??line['expected_quantity_base'].toString());
    final notes=TextEditingController(text:line['notes']?.toString()??'');
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:Text('${line['name']} · ${line['base_unit_name']}'),
      content:Column(mainAxisSize:MainAxisSize.min,children:[
        Text('${tr('الرصيد الدفتري','Book quantity','Quantité théorique')}: ${line['expected_quantity_base']}'),
        TextField(controller:controller,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr('الكمية الفعلية المعدودة','Physical counted quantity','Quantité réellement comptée'))),
        TextField(controller:notes,decoration:InputDecoration(labelText:tr('ملاحظات','Notes','Remarques'))),
      ]),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('حفظ العد','Save count','Enregistrer')))],
    ));
    if(ok==true){
      try{
        await db.recordStocktakeCount(lineId:line['id'] as int,countedQuantityBase:double.parse(controller.text),countedBy:(widget.user['id'] as num?)?.toInt()??1,notes:notes.text);
        await _loadStocktakeLines(selectedSessionId!);
        await refresh();
      }catch(e){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(e.toString())));}
    }
    controller.dispose();notes.dispose();
  }

  Future<void> _prepareStocktake()async{
    if(selectedSessionId==null)return;
    try{
      await db.prepareStocktakeAdjustment(sessionId:selectedSessionId!,preparedBy:(widget.user['id'] as num?)?.toInt()??1);
      await refresh();
      if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(tr('تم إعداد التسوية للمراجعة. لم يتغير المخزون.','Adjustment review prepared. Stock has not changed.','Régularisation préparée. Le stock n’a pas changé.'))));
    }catch(e){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(e.toString())));}
  }

  Future<void> _approveStocktake()async{
    if(selectedSessionId==null)return;
    try{
      await db.approveStocktakeSession(sessionId:selectedSessionId!,approvedBy:(widget.user['id'] as num?)?.toInt()??1);
      await refresh();
      if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(tr('تم اعتماد الجرد وتسوية فروقات المخزون','Stocktake approved and inventory variances adjusted','Inventaire approuvé et écarts régularisés'))));
    }catch(e){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(e.toString())));}
  }

  Future<void> flagInventoryCondition(Map<String,Object?> p,String conditionType) async {
    final batches=await db.productBatchBalances(p['id'] as int);
    final usable=batches.where((b)=>(b['remaining_quantity_base'] as num).toDouble()>0.000001).toList();
    if(usable.isEmpty){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(tr('لا توجد دفعات برصيد متاح','No batches with available stock','Aucun lot disponible'))));return;}
    final qty=TextEditingController(),reason=TextEditingController();
    int? selectedBatchId=usable.first['id'] as int;
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,setDialog)=>AlertDialog(
      title:Text(conditionType=='waste'?tr('تسجيل كمية هدر','Record wasted quantity','Enregistrer une quantité gaspillée'):tr('تسجيل كمية تالفة','Flag damaged quantity','Signaler une quantité endommagée')),
      content:Column(mainAxisSize:MainAxisSize.min,children:[
        Text('${p['name']} · ${p['base_unit_name']}'),
        DropdownButtonFormField<int>(
          value:selectedBatchId,
          isExpanded:true,
          decoration:InputDecoration(labelText:tr('دفعة المنتج','Product batch','Lot du produit')),
          items:usable.map((b)=>DropdownMenuItem(value:b['id'] as int,child:Text('#${b['id']} · ${b['expiry_date']??tr('بلا صلاحية','No expiry','Sans date')} · ${(b['remaining_quantity_base'] as num).toStringAsFixed(3)}'))).toList(),
          onChanged:(v)=>setDialog(()=>selectedBatchId=v),
        ),
        TextField(controller:qty,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:conditionType=='waste'?tr('كمية الهدر','Wasted quantity','Quantité gaspillée'):tr('الكمية التالفة','Damaged quantity','Quantité endommagée'))),
        TextField(controller:reason,decoration:InputDecoration(labelText:conditionType=='waste'?tr('سبب الهدر','Waste reason','Motif du gaspillage'):tr('سبب التلف','Reason','Motif'))),
      ]),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('تسجيل','Record','Enregistrer')))],
    )));
    if(ok==true){
      try{
        if(selectedBatchId==null)throw StateError('Select a batch');
        await db.flagInventoryCondition(productId:p['id'] as int,batchId:selectedBatchId!,conditionType:conditionType,quantityBase:double.parse(qty.text),reason:reason.text,createdBy:(widget.user['id'] as num?)?.toInt()??1);
        await refresh();
      }catch(e){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(e.toString())));}
    }
    qty.dispose();reason.dispose();
  }

  Future<void> writeOffInventoryCondition(Map<String,Object?> p,String conditionType) async {
    final batches=await db.productBatchBalances(p['id'] as int);
    final usable=batches.where((b){
      final available=(b['remaining_quantity_base'] as num).toDouble();
      if(available<=0.000001)return false;
      if(conditionType=='expired'){
        final expiry=DateTime.tryParse(b['expiry_date']?.toString()??'');
        final now=DateTime.now();
        return expiry!=null && expiry.isBefore(DateTime(now.year,now.month,now.day));
      }
      return true;
    }).toList();
    if(usable.isEmpty){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(tr('لا توجد دفعات مطابقة للاستبعاد','No eligible batches to write off','Aucun lot admissible à sortir'))));return;}
    final qty=TextEditingController(),reason=TextEditingController();
    int? selectedBatchId=usable.first['id'] as int;
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,setDialog)=>AlertDialog(
      title:Text(conditionType=='expired'?tr('استبعاد مخزون منتهي الصلاحية','Write off expired stock','Sortir le stock expiré'):conditionType=='waste'?tr('اعتماد استبعاد الهدر','Approve waste write-off','Approuver la sortie du gaspillage'):tr('اعتماد إتلاف كمية تالفة','Approve damaged stock write-off','Approuver la sortie du stock endommagé')),
      content:Column(mainAxisSize:MainAxisSize.min,children:[
        Text('${p['name']} · ${p['base_unit_name']}'),
        if(conditionType=='damaged')Text('${tr('التالف المسجل','Flagged damaged','Endommagé signalé')}: ${p['damaged_flagged_base']}'),
        if(conditionType=='waste')Text('${tr('الهدر المسجل','Flagged waste','Gaspillage signalé')}: ${p['waste_flagged_base']}'),
        DropdownButtonFormField<int>(
          value:selectedBatchId,isExpanded:true,
          decoration:InputDecoration(labelText:tr('دفعة المنتج','Product batch','Lot du produit')),
          items:usable.map((b)=>DropdownMenuItem(value:b['id'] as int,child:Text('#${b['id']} · ${b['expiry_date']??tr('بلا صلاحية','No expiry','Sans date')} · ${(b['remaining_quantity_base'] as num).toStringAsFixed(3)}'))).toList(),
          onChanged:(v)=>setDialog(()=>selectedBatchId=v),
        ),
        TextField(controller:qty,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr('الكمية المراد استبعادها','Quantity to write off','Quantité à sortir'))),
        TextField(controller:reason,decoration:InputDecoration(labelText:tr('سبب الاستبعاد','Write-off reason','Motif de sortie'))),
      ]),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('اعتماد الاستبعاد','Approve write-off','Approuver')))],
    )));
    if(ok==true){
      try{
        if(selectedBatchId==null)throw StateError('Select a batch');
        await db.writeOffDamagedInventory(productId:p['id'] as int,batchId:selectedBatchId!,quantityBase:double.parse(qty.text),approvedBy:(widget.user['id'] as num?)?.toInt()??1,reason:reason.text,conditionType:conditionType);
        await refresh();
        if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(tr('تم استبعاد الكمية وتسجيل أثرها المحاسبي','Quantity written off and accounting impact posted','Quantité sortie et impact comptable comptabilisé'))));
      }catch(e){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(e.toString())));}
    }
    qty.dispose();reason.dispose();
  }

  @override Widget build(BuildContext context)=>Directionality(
    textDirection:ar?TextDirection.rtl:TextDirection.ltr,
    child:Scaffold(
      appBar:AppBar(
        title:Text(tr('جرد وحالة المخزون','Inventory status & stocktake','État et inventaire du stock')),
        actions:[
          IconButton(
            tooltip:tr('طباعة المخزون المتبقي','Print remaining inventory','Imprimer le stock restant'),
            icon:const Icon(Icons.print_outlined),
            onPressed:loading?null:_printRemainingInventory,
          ),
          IconButton(
            tooltip:tr('مخزون أول المدة','Opening inventory','Stock initial'),
            icon:const Icon(Icons.inventory_2_outlined),
            onPressed:()async{
              await Navigator.push(context,MaterialPageRoute(builder:(_)=>OpeningStockScreen(
                language:widget.language,user:widget.user,currencyCode:widget.currencyCode,
              )));
              await refresh();
            },
          ),
        ],
      ),
      body:loading?const Center(child:CircularProgressIndicator()):RefreshIndicator(
        onRefresh:refresh,
        child:ListView(padding:const EdgeInsets.all(12),children:[
          Card(child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
            Row(children:[
              Expanded(child:Text(tr('الجرد الفعلي للمخزون','Physical stocktake','Inventaire physique'),style:Theme.of(context).textTheme.titleMedium)),
              FilledButton.icon(onPressed:_startStocktake,icon:const Icon(Icons.playlist_add_check),label:Text(tr('بدء جرد','Start count','Démarrer'))),
            ]),
            if(sessions.isNotEmpty)...[
              DropdownButtonFormField<int>(
                value:selectedSessionId,
                decoration:InputDecoration(labelText:tr('جلسة الجرد','Stocktake session','Session d’inventaire')),
                items:sessions.map((s)=>DropdownMenuItem(value:s['id'] as int,child:Text('${s['session_no']} · ${sessionStatusLabel(s['status'].toString())} · ${s['counted_count']}/${s['line_count']}'))).toList(),
                onChanged:(v)async{if(v!=null){setState(()=>selectedSessionId=v);await _loadStocktakeLines(v);}},
              ),
              if(sessions.firstWhere((s)=>s['id']==selectedSessionId)['status']=='draft')...[
                if(stocktakeReview==null || stocktakeReview!['status']!='reviewed')
                  Align(alignment:AlignmentDirectional.centerEnd,child:FilledButton.icon(onPressed:_prepareStocktake,icon:const Icon(Icons.fact_check_outlined),label:Text(tr('إعداد التسوية للمراجعة','Prepare adjustment review','Préparer la régularisation')))),
                if(stocktakeReview!=null && stocktakeReview!['status']=='reviewed')...[
                  Card(color:Theme.of(context).colorScheme.surfaceContainerHighest,child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
                    Text(tr('مراجعة تسوية الجرد','Stocktake adjustment review','Vérification de régularisation'),style:Theme.of(context).textTheme.titleSmall),
                    Text('${tr('تكلفة العجز','Shortage cost','Coût du déficit')}: ${((stocktakeReview!['shortage_cost_minor'] as num).toDouble()/1000).toStringAsFixed(3)} ${widget.currencyCode}'),
                    Text('${tr('قيمة الزيادة','Surplus value','Valeur de l’excédent')}: ${((stocktakeReview!['surplus_cost_minor'] as num).toDouble()/1000).toStringAsFixed(3)} ${widget.currencyCode}'),
                    ...(stocktakeReview!['lines'] as List).map((item)=>Text('${item['name']}: ${(item['variance_quantity_base'] as num).toStringAsFixed(3)} · ${item['valuation_method']} · ${(((item['cost_minor'] as num).toDouble())/1000).toStringAsFixed(3)} ${widget.currencyCode}')),
                    Text(tr('لم يتم تعديل المخزون أو ترحيل قيد محاسبي حتى الآن.','No stock or accounting entries have been posted yet.','Aucun stock ni écriture comptable n’a encore été modifié.')),
                  ]))),
                  Align(alignment:AlignmentDirectional.centerEnd,child:FilledButton.icon(onPressed:_approveStocktake,icon:const Icon(Icons.verified),label:Text(tr('اعتماد الجرد النهائي','Final stocktake approval','Approuver définitivement l’inventaire')))),
                ],
              ],
              ...stocktakeLines.map((line){
                final counted=line['counted_quantity_base'];
                final variance=(line['variance_quantity_base'] as num?)?.toDouble();
                return ListTile(
                  dense:true,contentPadding:EdgeInsets.zero,
                  title:Text('${line['name']}'),
                  subtitle:Text('${tr('الدفتري','Expected','Théorique')}: ${line['expected_quantity_base']} · ${tr('المعدود','Counted','Compté')}: ${counted??'—'} · ${tr('الفرق','Variance','Écart')}: ${variance?.toStringAsFixed(3)??'—'} ${line['base_unit_name']}'),
                  trailing:sessions.firstWhere((s)=>s['id']==selectedSessionId)['status']=='draft'?IconButton(icon:const Icon(Icons.edit_note),onPressed:()=>_countStocktakeLine(line)):null,
                );
              }),
            ] else Text(tr('لا توجد جلسات جرد بعد','No stocktake sessions yet','Aucune session d’inventaire')),
          ]))),
          Wrap(spacing:8,runSpacing:8,children:[
            for(final item in <String>['all','low','empty','near','expired','stagnant','damaged','waste'])
              ChoiceChip(label:Text(item=='all'?tr('الكل','All','Tout'):label(item)),selected:filter==item,onSelected:(_)=>setState(()=>filter=item)),
          ]),
          const SizedBox(height:8),
          Card(child:Padding(padding:const EdgeInsets.all(12),child:Wrap(spacing:20,runSpacing:10,children:[
            Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
              Text(tr('إجمالي المنتهي المتبقي','Expired stock remaining','Stock expiré restant')),
              Text(totalExpiredStockBase.toStringAsFixed(3),style:Theme.of(context).textTheme.titleLarge),
            ]),
            Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
              Text(tr('إجمالي الكميات المستبعدة','Total quantities written off','Quantités totales sorties')),
              Text(totalWrittenOffBase.toStringAsFixed(3),style:Theme.of(context).textTheme.titleLarge),
            ]),
          ]))),
          const SizedBox(height:8),
          ...rows.where((p)=>filter=='all'||status(p)==filter).map((p){
            final state=status(p);
            final qty=(p['stock_base'] as num?)?.toDouble()??0;
            final damaged=(p['damaged_flagged_base'] as num?)?.toDouble()??0;
            final waste=(p['waste_flagged_base'] as num?)?.toDouble()??0;
            final expired=(p['expired_stock_base'] as num?)?.toDouble()??0;
            final available=(qty-damaged-waste-expired).clamp(0.0,qty);
            return Card(child:ListTile(
              title:Text('${p['name']}'),
              subtitle:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
                Text('${tr('الرصيد الفعلي','Physical balance','Stock physique')}: $qty ${p['base_unit_name']}'),
                Text('${tr('الصالح للصرف','Available to issue','Disponible à sortir')}: $available ${p['base_unit_name']}'),
                if(damaged>0)Text('${tr('التالف المسجل','Flagged damaged','Endommagé signalé')}: $damaged ${p['base_unit_name']}'),
                if(waste>0)Text('${tr('الهدر المسجل','Flagged waste','Gaspillage signalé')}: $waste ${p['base_unit_name']}'),
                if(((p['expired_stock_base'] as num?)?.toDouble()??0)>0)Text('${tr('المنتهي المتبقي','Expired remaining','Stock expiré restant')}: ${(p['expired_stock_base'] as num).toStringAsFixed(3)} ${p['base_unit_name']}'),
                if(((p['written_off_base'] as num?)?.toDouble()??0)>0)Text('${tr('إجمالي المستبعد','Total written off','Total sorti')}: ${(p['written_off_base'] as num).toStringAsFixed(3)} ${p['base_unit_name']}'),
                if(p['nearest_expiry_date']!=null)Text('${tr('أقرب صلاحية','Nearest expiry','Expiration la plus proche')}: ${p['nearest_expiry_date']}'),
                Text(label(state),style:TextStyle(fontWeight:FontWeight.w600,color:state=='good'?Colors.green:Colors.deepOrange)),
              ]),
              isThreeLine:true,
              trailing:Wrap(spacing:2,children:[
                IconButton(tooltip:tr('تسجيل تالف','Flag damaged','Signaler endommagé'),icon:const Icon(Icons.report_problem_outlined),onPressed:()=>flagInventoryCondition(p,'damaged')),
                IconButton(tooltip:tr('تسجيل هدر','Record waste','Signaler gaspillage'),icon:const Icon(Icons.delete_outline),onPressed:()=>flagInventoryCondition(p,'waste')),
                if(damaged>0)IconButton(tooltip:tr('اعتماد استبعاد التالف','Approve write-off','Approuver la sortie'),icon:const Icon(Icons.delete_sweep_outlined),onPressed:()=>writeOffInventoryCondition(p,'damaged')),
                if(waste>0)IconButton(tooltip:tr('اعتماد استبعاد الهدر','Approve waste write-off','Approuver la sortie du gaspillage'),icon:const Icon(Icons.delete_outline),onPressed:()=>writeOffInventoryCondition(p,'waste')),
                if(state=='expired')IconButton(tooltip:tr('استبعاد المنتهي','Write off expired','Sortir les produits expirés'),icon:const Icon(Icons.event_busy_outlined),onPressed:()=>writeOffInventoryCondition(p,'expired')),
              ]),
            ));
          }),
        ]),
      ),
    ),
  );
}
