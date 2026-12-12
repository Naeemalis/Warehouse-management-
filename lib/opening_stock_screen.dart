import 'package:flutter/material.dart';
import 'data/master_data_transfer.dart';
import 'data/opening_stock_operations.dart';
import 'data/wms_database.dart';

class OpeningStockScreen extends StatefulWidget {
  const OpeningStockScreen({super.key,required this.language,required this.user,required this.currencyCode});
  final String language;
  final Map<String,Object?> user;
  final String currencyCode;
  @override
  State<OpeningStockScreen> createState()=>_OpeningStockScreenState();
}

class _OpeningStockScreenState extends State<OpeningStockScreen>{
  final db=WmsDatabase.instance;
  List<Map<String,Object?>> sessions=[];
  List<Map<String,Object?>> lines=[];
  int? selectedId;
  bool loading=true;
  bool importing=false;
  bool get ar=>widget.language=='ar';
  String tr(String a,String e,String f)=>ar?a:(widget.language=='fr'?f:e);
  int get userId=>(widget.user['id'] as num?)?.toInt()??1;
  String get today=>DateTime.now().toIso8601String().substring(0,10);
  String money(num value)=>'${(value/1000).toStringAsFixed(3)} ${widget.currencyCode}';
  String sessionStatusLabel(Object? status)=>switch(status?.toString()){
    'draft'=>tr('مسودة','Draft','Brouillon'),
    'approved'=>tr('معتمدة','Approved','Approuvé'),
    'cancelled'=>tr('ملغاة','Cancelled','Annulé'),
    _=>tr('حالة غير معروفة','Unknown status','Statut inconnu'),
  };

  @override void initState(){super.initState();refresh();}
  Future<void> refresh()async{
    setState(()=>loading=true);
    final result=await db.openingStockSessions();
    if(!mounted)return;
    setState((){
      sessions=result;
      if(selectedId==null&&result.isNotEmpty)selectedId=result.first['id'] as int;
      loading=false;
    });
    if(selectedId!=null)await loadLines(selectedId!);
  }
  Future<void> loadLines(int id)async{
    final result=await db.openingStockLines(id);
    if(mounted)setState(()=>lines=result);
  }

  Future<void> createSession()async{
    final now=DateTime.now();
    final picked=await showDatePicker(context:context,initialDate:now,firstDate:DateTime(2000),lastDate:now);
    if(picked==null)return;
    try{
      final id=await db.createOpeningStockSession(
        effectiveDate:'${picked.year.toString().padLeft(4,'0')}-${picked.month.toString().padLeft(2,'0')}-${picked.day.toString().padLeft(2,'0')}',
        createdBy:userId,
      );
      if(!mounted)return;
      setState(()=>selectedId=id);
      await refresh();
    }catch(e){if(mounted)message(e.toString());}
  }

  Future<void> addLine()async{
    if(selectedId==null)return;
    final products=await db.listProducts();
    if(products.isEmpty){message(tr('أضف تعريف المنتجات أولاً.','Create products first.','Créez d’abord les produits.'));return;}
    int productId=products.first['id'] as int;
    List<Map<String,Object?>> units=await db.listUnits(productId);
    if(units.isEmpty){message(tr('المنتج المحدد لا يحتوي على وحدات معرفة.','The selected product has no configured units.','Aucune unité configurée pour ce produit.'));return;}
    int? unitId=units.first['id'] as int;
    final qty=TextEditingController();
    final cost=TextEditingController();
    String? expiry;
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,setLocal)=>AlertDialog(
      title:Text(tr('إضافة دفعة مخزون افتتاحي','Add opening stock batch','Ajouter un lot de stock initial')),
      content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        DropdownButtonFormField<int>(
          value:productId,isExpanded:true,
          decoration:InputDecoration(labelText:tr('المنتج','Product','Produit')),
          items:products.map((p)=>DropdownMenuItem(value:p['id'] as int,child:Text(p['name'].toString(),overflow:TextOverflow.ellipsis))).toList(),
          onChanged:(value)async{
            if(value==null)return;
            final loaded=await db.listUnits(value);
            setLocal(() { productId=value; units=loaded; unitId=loaded.isEmpty?null:loaded.first['id'] as int; });
          },
        ),
        const SizedBox(height:8),
        DropdownButtonFormField<int>(
          value:unitId,isExpanded:true,
          decoration:InputDecoration(labelText:tr('وحدة الإدخال','Entry unit','Unité de saisie')),
          items:units.map((u)=>DropdownMenuItem(value:u['id'] as int,child:Text('${u['unit_name']} · ×${u['factor_to_base']}'))).toList(),
          onChanged:(v)=>setLocal(()=>unitId=v),
        ),
        const SizedBox(height:8),
        TextField(controller:qty,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr('الكمية الافتتاحية','Opening quantity','Quantité initiale'))),
        const SizedBox(height:8),
        TextField(controller:cost,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr('تكلفة وحدة الإدخال','Cost per entry unit','Coût par unité de saisie'))),
        const SizedBox(height:8),
        OutlinedButton.icon(
          onPressed:()async{
            final value=await showDatePicker(context:ctx,initialDate:DateTime.now(),firstDate:DateTime(2000),lastDate:DateTime(2100));
            if(value!=null)setLocal(()=>expiry='${value.year.toString().padLeft(4,'0')}-${value.month.toString().padLeft(2,'0')}-${value.day.toString().padLeft(2,'0')}');
          },
          icon:const Icon(Icons.event),label:Text(expiry??tr('تاريخ الصلاحية (اختياري)','Expiry date (optional)','Date d’expiration (facultatif)')),
        ),
      ])),
      actions:[
        TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),
        FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('إضافة','Add','Ajouter'))),
      ],
    )));
    if(ok==true){
      try{
        final q=double.tryParse(qty.text.trim().replaceAll(',','.'));
        final c=double.tryParse(cost.text.trim().replaceAll(',','.'));
        if(q==null||!q.isFinite||q<=0||c==null||!c.isFinite||c<0||unitId==null){
          message(tr('أدخل كمية أكبر من صفر وتكلفة غير سالبة واختر وحدة صحيحة.','Enter a quantity greater than zero, a non-negative cost and a valid unit.','Saisissez une quantité supérieure à zéro, un coût non négatif et une unité valide.'));
          qty.dispose();cost.dispose();return;
        }
        final selected=units.firstWhere((u)=>u['id']==unitId);
        await db.addOpeningStockLine(
          sessionId:selectedId!,productId:productId,
          unitName:selected['unit_name'] as String,
          factorToBase:(selected['factor_to_base'] as num).toDouble(),
          quantity:q,unitCostMinor:(c*1000).round(),expiryDate:expiry,
        );
        await loadLines(selectedId!);
      }catch(e){message(tr('تعذر إضافة الدفعة. تحقق من البيانات وحاول مجدداً.','Could not add the batch. Check the values and try again.','Impossible d’ajouter le lot. Vérifiez les données et réessayez.'));}
    }
    qty.dispose();cost.dispose();
  }


  Future<void> importRows() async {
    if(selectedId==null)return;
    try {
      final picked=await MasterDataTransfer.pickImportFile();
      if(picked==null)return;
      if(mounted)setState(()=>importing=true);
      final rows=await MasterDataTransfer.readRowsInBackground(picked.bytes,picked.name);
      if(rows.isEmpty){message(tr('الملف لا يحتوي على بيانات.','The file contains no data.','Le fichier ne contient aucune donnée.'));return;}
      final result=await db.importOpeningStockRows(sessionId:selectedId!,rows:rows);
      await loadLines(selectedId!);
      final inserted=result['inserted'] as int;
      final skipped=result['skipped'] as int;
      message(tr('تم استيراد '+inserted.toString()+' صف، وتجاوز '+skipped.toString(),
        'Imported '+inserted.toString()+' rows; skipped '+skipped.toString(),
        inserted.toString()+' lignes importées ; '+skipped.toString()+' ignorées'));
      final errors=List<String>.from(result['errors'] as List);
      if(result['errors_truncated']==true) {
        errors.add(tr('تم إخفاء بقية الأخطاء لتجنب تجميد الشاشة. أصلح أول 100 خطأ ثم أعد الاستيراد.','Further errors were hidden to keep the screen responsive. Fix the first 100 errors and retry.','Les autres erreurs ont été masquées pour préserver la réactivité. Corrigez les 100 premières erreurs puis réessayez.'));
      }
      if(errors.isNotEmpty && mounted) {
        await showDialog<void>(context:context,builder:(ctx)=>AlertDialog(
          title:Text(tr('تفاصيل الصفوف المتجاوزة','Skipped rows','Lignes ignorées')),
          content:SizedBox(width:420,child:SingleChildScrollView(child:Text(errors.join('\\n')))),
          actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:Text(tr('إغلاق','Close','Fermer')))],
        ));
      }
    } catch(e) { message(tr('تعذر استيراد الملف: ','Import failed: ','Échec de l’import : ')+e.toString()); }
    finally { if(mounted)setState(()=>importing=false); }
  }

  Future<void> exportRows() async {
    if(selectedId==null)return;
    try {
      final rows=await db.openingStockLines(selectedId!);
      final exportRows=rows.map((line)=> <String,String>{
        'product_name':line['product_name_snapshot']?.toString()??'',
        'unit_name':line['unit_name_snapshot']?.toString()??'',
        'quantity':line['entered_quantity']?.toString()??'',
        'unit_cost':((line['unit_cost_minor'] as num? ?? 0)/1000).toStringAsFixed(3),
        'base_quantity':line['base_quantity']?.toString()??'',
        'expiry_date':line['expiry_date']?.toString()??'',
      }).toList();
      final headers=['product_name','unit_name','quantity','unit_cost','base_quantity','expiry_date'];
      final bytes=MasterDataTransfer.encodeRows(headers,exportRows,csv:false);
      await MasterDataTransfer.shareExport(bytes:bytes,filename:'opening_stock_${selectedId}.xlsx',csv:false);
    } catch(e) { message(tr('تعذر تصدير البيانات: ','Export failed: ','Échec de l’export : ')+e.toString()); }
  }

  Future<void> approve()async{
    if(selectedId==null)return;
    final yes=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:Text(tr('اعتماد مخزون أول المدة؟','Approve opening inventory?','Approuver le stock initial ?')),
      content:Text(tr('سيُرحّل المخزون إلى الدفعات وحركات المخزون بتكلفته وتواريخ صلاحيته. لا يمكن اعتماد مخزون افتتاحي ثانٍ بعد ذلك.','This posts opening stock into FIFO batches and stock movements with cost and expiry. A second opening balance cannot be posted.','Le stock sera intégré aux lots FIFO avec coût et expiration. Un second stock initial ne pourra pas être validé.')),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('رجوع','Back','Retour'))),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('اعتماد نهائي','Approve','Approuver')))],
    ));
    if(yes!=true)return;
    if(mounted)setState(()=>importing=true);
    try{
      await db.approveOpeningStockSession(sessionId:selectedId!,approvedBy:userId);
      await refresh();
      if(mounted)message(tr('تم اعتماد مخزون أول المدة وترحيله.','Opening inventory posted successfully.','Le stock initial a été comptabilisé.'));
    }catch(e){message(e.toString());}
    finally{if(mounted)setState(()=>importing=false);}
  }
  void message(String value){if(!mounted)return;ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(value)));}

  @override
  Widget build(BuildContext context) {
    final selectedSession=sessions.isEmpty?null:sessions.firstWhere(
      (s)=>s['id']==selectedId,orElse:()=>sessions.first,
    );
    final isDraft=selectedSession?['status']=='draft';
    return Directionality(
      textDirection:ar?TextDirection.rtl:TextDirection.ltr,
      child:Scaffold(
        appBar:AppBar(
          title:Text(tr('مخزون أول المدة','Opening inventory','Stock initial')),
          actions:[IconButton(onPressed:loading||importing?null:refresh,icon:const Icon(Icons.refresh))],
        ),
        body:loading
          ?const Center(child:CircularProgressIndicator())
          :Column(children:[
            if(importing) const LinearProgressIndicator(minHeight:3),
            if(sessions.isEmpty)
              Expanded(child:Center(child:Card(
                margin:const EdgeInsets.all(16),
                child:Padding(padding:const EdgeInsets.all(18),child:Column(
                  mainAxisSize:MainAxisSize.min,children:[
                    const Icon(Icons.inventory_2_outlined,size:42),
                    const SizedBox(height:8),
                    Text(tr('لم يتم تسجيل مخزون أول المدة. أدخل أرصدة المنتجات قبل بدء الحركات.','No opening inventory has been recorded. Enter product balances before posting stock.','Aucun stock initial enregistré. Saisissez les soldes avant les mouvements.')),
                    const SizedBox(height:12),
                    FilledButton.icon(onPressed:createSession,icon:const Icon(Icons.add),label:Text(tr('بدء إدخال المخزون','Start opening inventory','Saisir le stock initial'))),
                  ],
                )),
              )))
            else ...[
              Padding(
                padding:const EdgeInsets.fromLTRB(12,10,12,4),
                child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
                  DropdownButtonFormField<int>(
                    value:selectedId,
                    decoration:InputDecoration(labelText:tr('جلسة المخزون الافتتاحي','Opening inventory session','Session de stock initial')),
                    items:sessions.map((s)=>DropdownMenuItem(
                      value:s['id'] as int,
                      child:Text('${s['session_no']} · ${s['effective_date']} · ${sessionStatusLabel(s['status'])}'),
                    )).toList(),
                    onChanged:importing?null:(v)async{if(v!=null){setState(()=>selectedId=v);await loadLines(v);}},
                  ),
                  const SizedBox(height:8),
                  Wrap(spacing:8,runSpacing:8,children:[
                    if(isDraft==true) ...[
                      FilledButton.icon(onPressed:importing?null:addLine,icon:const Icon(Icons.add),label:Text(tr('إضافة دفعة','Add batch','Ajouter un lot'))),
                      OutlinedButton.icon(onPressed:importing?null:importRows,icon:const Icon(Icons.file_upload_outlined),label:Text(tr('استيراد Excel / CSV','Import Excel / CSV','Importer Excel / CSV'))),
                      OutlinedButton.icon(onPressed:importing?null:approve,icon:const Icon(Icons.verified),label:Text(tr('اعتماد وترحيل','Approve & post','Approuver et comptabiliser'))),
                    ],
                    OutlinedButton.icon(onPressed:importing?null:exportRows,icon:const Icon(Icons.file_download_outlined),label:Text(tr('تصدير Excel','Export Excel','Exporter Excel'))),
                  ]),
                  const SizedBox(height:4),
                  Text('${tr('عدد دفعات المخزون','Opening stock lines','Lignes de stock initial')}: ${lines.length}',
                    style:Theme.of(context).textTheme.bodySmall),
                ]),
              ),
              Expanded(
                child:lines.isEmpty
                  ?Center(child:Text(tr('لا توجد دفعات بعد.','No stock lines yet.','Aucune ligne pour le moment.')))
                  :ListView.builder(
                    padding:const EdgeInsets.fromLTRB(12,4,12,12),
                    itemCount:lines.length,
                    itemBuilder:(context,index){
                      final line=lines[index];
                      return Card(child:ListTile(
                        leading:const Icon(Icons.inventory_2),
                        title:Text('${line['product_name_snapshot']} · ${line['unit_name_snapshot']}'),
                        subtitle:Text('${line['entered_quantity']} × ${money(line['unit_cost_minor'] as num)} · ${tr('الأساس','Base','Base')}: ${line['base_quantity']} · ${line['expiry_date']??tr('بلا صلاحية','No expiry','Sans expiration')}'),
                        trailing:isDraft==true
                          ?IconButton(
                            icon:const Icon(Icons.delete_outline),
                            onPressed:importing?null:()async{
                              await db.removeOpeningStockLine(line['id'] as int);
                              await loadLines(selectedId!);
                            },
                          )
                          :const Icon(Icons.lock_outline),
                      ));
                    },
                  ),
              ),
            ],
            Padding(
              padding:const EdgeInsets.fromLTRB(12,4,12,10),
              child:Text(tr(
                'ملاحظة رقابية: لا يسمح النظام بترحيل مخزون أول المدة إذا كانت هناك حركات مخزون سابقة؛ لتجنب مضاعفة الرصيد. استخدم الجرد المعتمد لتصحيح المخزون بعد بدء التشغيل.',
                'Control: posting is blocked if stock movements already exist, preventing duplicate opening stock. Use an approved stocktake for later corrections.',
                'Contrôle : le report est bloqué si des mouvements existent déjà afin d’éviter un double comptage. Utilisez un inventaire approuvé pour les corrections.',
              ),style:Theme.of(context).textTheme.bodySmall),
            ),
          ]),
      ),
    );
  }
}
