import 'package:flutter/material.dart';
import 'data/wms_database.dart';
import 'data/manufacturing_schema.dart';

class ManufacturingScreen extends StatefulWidget {
  const ManufacturingScreen({super.key,required this.userId,required this.language,required this.minorDigits});
  final int userId;
  final String language;
  final int minorDigits;
  @override
  State<ManufacturingScreen> createState()=>_ManufacturingScreenState();
}
class _ManufacturingScreenState extends State<ManufacturingScreen>{
  final db=WmsDatabase.instance;
  List<Map<String,Object?>> products=[],boms=[],orders=[],locations=[],employees=[],profitability=[];
  bool loading=true;
  String tr(String a,String e,String f)=>language=='fr'?f:(language=='en'?e:a);
  String get language=>widget.language;
  int get currencyScale=>widget.minorDigits==0?1:(widget.minorDigits==1?10:(widget.minorDigits==2?100:1000));
  int moneyMinor(String value)=>((double.tryParse(value.replaceAll(',','.'))??0)*currencyScale).round()*(1000~/currencyScale);
  @override void initState(){super.initState();refresh();}
  Future<void> refresh() async{
    setState(()=>loading=true);
    try{
      final r=await Future.wait([db.listProducts(),db.listManufacturingBoms(),db.listManufacturingOrders(),db.listStockLocations(),db.listManufacturingEmployees(),db.manufacturingProductProfitability()]);
      if(!mounted)return;
      setState(() { products=r[0]; boms=r[1]; orders=r[2]; locations=r[3]; employees=r[4]; profitability=r[5]; loading=false; });
    }catch(e){if(mounted)setState(()=>loading=false);msg(e.toString());}
  }
  void msg(String s){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(s)));}
  Future<void> newProduct() async{
    final n=TextEditingController(),u=TextEditingController(),code=TextEditingController(),price=TextEditingController(text:'0');
    String mode='count';
    final ok=await showDialog<bool>(context:context,builder:(c)=>StatefulBuilder(builder:(c,ss)=>AlertDialog(
      title:Text(tr('منتج نهائي جديد','New finished product','Nouveau produit fini')),
      content:Column(mainAxisSize:MainAxisSize.min,children:[
        TextField(controller:n,decoration:InputDecoration(labelText:tr('اسم المنتج','Product name','Nom du produit'))),
        TextField(controller:u,decoration:InputDecoration(labelText:tr('وحدة الأساس','Base unit','Unité de base'))),
        TextField(controller:code,decoration:InputDecoration(labelText:tr('الباركود (اختياري)','Barcode (optional)','Code-barres (facultatif)'))),
        TextField(controller:price,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr('سعر البيع للوحدة الأساسية','Base-unit selling price','Prix de vente unité de base'))),
        DropdownButtonFormField<String>(value:mode,decoration:InputDecoration(labelText:tr('طريقة قياس الصنف','Product measurement type','Type de mesure du produit')),items:[DropdownMenuItem(value:'count',child:Text(tr('عددي','Count','Comptage'))),DropdownMenuItem(value:'weight',child:Text(tr('وزني','Weight','Poids'))),DropdownMenuItem(value:'volume',child:Text(tr('حجمي','Volume','Volume')))],onChanged:(v)=>ss(()=>mode=v??'count')),
      ]),
      actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:Text(tr('إلغاء','Cancel','Annuler'))),FilledButton(onPressed:()=>Navigator.pop(c,true),child:Text(tr('حفظ','Save','Enregistrer')))],
    )));
    if(ok==true){try{await db.createManufacturingProduct(name:n.text,baseUnitName:u.text,code:code.text,trackingMode:mode,salePriceMinor:moneyMinor(price.text));await refresh();}catch(e){msg(e.toString());}}
    n.dispose();u.dispose();code.dispose();price.dispose();
  }
  Future<void> newRecipe() async{
    if(products.length<2){msg(tr('أضف المنتج النهائي والمواد أولاً','Add products and materials first','Ajoutez les produits et matières'));return;}
    int? output=products.first['id'] as int,component;
    final outputQty=TextEditingController(text:'1'),quantity=TextEditingController();
    final parts=<Map<String,Object?>>[];
    await showDialog<void>(context:context,builder:(c)=>StatefulBuilder(builder:(c,ss)=>AlertDialog(
      title:Text(tr('وصفة التصنيع','Manufacturing recipe','Recette de fabrication')),
      content:SizedBox(width:450,child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        DropdownButtonFormField<int>(value:output,decoration:InputDecoration(labelText:tr('المنتج الناتج','Finished product','Produit fini')),items:products.map((p)=>DropdownMenuItem(value:p['id'] as int,child:Text(p['name'].toString()))).toList(),onChanged:(v)=>ss(()=>output=v)),
        TextField(controller:outputQty,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr('كمية الناتج القياسية','Standard output','Sortie standard'))),
        DropdownButtonFormField<int>(value:component,decoration:InputDecoration(labelText:tr('المادة الخام','Raw material','Matière première')),items:products.where((p)=>p['id']!=output).map((p)=>DropdownMenuItem(value:p['id'] as int,child:Text(p['name'].toString()))).toList(),onChanged:(v)=>ss(()=>component=v)),
        TextField(controller:quantity,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr('كمية المادة بوحدة الأساس','Material quantity in base unit','Quantité matière en unité de base'))),
        TextButton.icon(onPressed:(){final q=double.tryParse(quantity.text.replaceAll(',','.'))??0;if(component==null||q<=0)return;if(parts.any((x)=>x['product_id']==component))return;final p=products.firstWhere((x)=>x['id']==component);ss(()=>parts.add({'product_id':component,'quantity_base':q,'name':p['name'],'unit':p['base_unit_name']}));quantity.clear();component=null;},icon:const Icon(Icons.add),label:Text(tr('إضافة المادة للوصفة','Add component','Ajouter composant'))),
        ...parts.map((p)=>ListTile(dense:true,title:Text(p['name'].toString()),subtitle:Text(p['quantity_base'].toString()+' '+p['unit'].toString()),trailing:IconButton(icon:const Icon(Icons.close),onPressed:()=>ss(()=>parts.remove(p))))),
      ]))),
      actions:[TextButton(onPressed:()=>Navigator.pop(c),child:Text(tr('إغلاق','Close','Fermer'))),FilledButton(onPressed:parts.isEmpty?null:()async{final q=double.tryParse(outputQty.text.replaceAll(',','.'))??0;if(output==null||q<=0)return;try{await db.saveManufacturingBom(outputProductId:output!,standardOutputQuantity:q,components:parts,createdBy:widget.userId);if(c.mounted)Navigator.pop(c);await refresh();}catch(e){msg(e.toString());}},child:Text(tr('حفظ الوصفة','Save recipe','Enregistrer recette')))],
    )));
    outputQty.dispose();quantity.dispose();
  }
  Future<void> newOrder() async{
    if(boms.isEmpty){msg(tr('أنشئ وصفة أولاً','Create a recipe first','Créez une recette'));return;}
    final factoryLocations=locations.where((x)=>x['location_type']=='factory').toList();
    if(factoryLocations.isEmpty){msg(tr('مخزن المصنع غير مهيأ','Factory warehouse missing','Entrepôt usine absent'));return;}
    int? bom=boms.first['id'] as int,loc=factoryLocations.first['id'] as int;
    final qty=TextEditingController(text:'1');
    final ok=await showDialog<bool>(context:context,builder:(c)=>StatefulBuilder(builder:(c,ss)=>AlertDialog(
      title:Text(tr('أمر إنتاج جديد','New production order','Nouvel ordre de production')),
      content:Column(mainAxisSize:MainAxisSize.min,children:[
        DropdownButtonFormField<int>(value:bom,items:boms.map((b)=>DropdownMenuItem(value:b['id'] as int,child:Text(b['output_product_name'].toString()+' V'+b['version'].toString()))).toList(),onChanged:(v)=>ss(()=>bom=v)),
        TextField(controller:qty,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr('الكمية المطلوبة','Target quantity','Quantité cible'))),
        DropdownButtonFormField<int>(value:loc,items:factoryLocations.map((l)=>DropdownMenuItem(value:l['id'] as int,child:Text(l['name'].toString()))).toList(),onChanged:(v)=>ss(()=>loc=v)),
      ]),
      actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:Text(tr('إلغاء','Cancel','Annuler'))),FilledButton(onPressed:()=>Navigator.pop(c,true),child:Text(tr('إرسال صرف المواد للاعتماد','Submit material issue','Soumettre sortie matière')))],
    )));
    if(ok==true&&bom!=null&&loc!=null){try{final q=double.tryParse(qty.text.replaceAll(',','.'))??0;await db.createManufacturingOrder(bomId:bom!,plannedQuantity:q,factoryLocationId:loc!,createdBy:widget.userId);await refresh();msg(tr('أُنشئ أمر الإنتاج. اعتمد صرف المواد من طلبات الاعتماد.','Order created. Approve its material issue in Approvals.','Ordre créé. Approuvez la sortie dans les validations.'));}catch(e){msg(e.toString());}}
    qty.dispose();
  }
  Future<void> assignTeam(Map<String,Object?> order) async{
    if(employees.isEmpty){msg(tr('لا يوجد موظفون نشطون. أضف الموظفين أولاً من الموارد البشرية.','No active employees. Add employees in HR first.','Aucun employé actif. Ajoutez-les dans RH.'));return;}
    final id=order['id'] as int;
    final current=await db.listManufacturingTeam(id);
    final leads=current.where((x)=>x['work_role']=='responsible').map((x)=>x['user_id'] as int).toList();
    int? responsible=leads.isEmpty?null:leads.first;
    final assistants=current.where((x)=>x['work_role']=='assistant').map((x)=>x['user_id'] as int).toSet();
    final selected=<int>{...assistants};
    final ok=await showDialog<bool>(context:context,builder:(c)=>StatefulBuilder(builder:(c,ss)=>AlertDialog(
      title:Text(tr('فريق الإنتاج','Production team','Équipe de production')),
      content:SizedBox(width:420,child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        DropdownButtonFormField<int>(value:responsible,decoration:InputDecoration(labelText:tr('مسؤول الإنتاج / الطباخ','Production lead / cook','Responsable / cuisinier')),items:employees.map((e)=>DropdownMenuItem(value:e['id'] as int,child:Text(e['full_name'].toString()))).toList(),onChanged:(v)=>ss(()=>responsible=v)),
        const Divider(),
        Align(alignment:AlignmentDirectional.centerStart,child:Text(tr('المساعدون','Assistants','Assistants'))),
        ...employees.where((e)=>e['id']!=responsible).map((e)=>CheckboxListTile(dense:true,contentPadding:EdgeInsets.zero,title:Text(e['full_name'].toString()),value:selected.contains(e['id']),onChanged:(v)=>ss(()=>v==true?selected.add(e['id'] as int):selected.remove(e['id'] as int)))),
      ]))),
      actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:Text(tr('إلغاء','Cancel','Annuler'))),FilledButton(onPressed:responsible==null?null:()=>Navigator.pop(c,true),child:Text(tr('حفظ الفريق','Save team','Enregistrer')))],
    )));
    if(ok==true&&responsible!=null){try{await db.saveManufacturingTeam(orderId:id,responsibleUserId:responsible!,assistantUserIds:selected.toList(),userId:widget.userId);msg(tr('تم حفظ فريق الإنتاج','Production team saved','Équipe enregistrée'));await refresh();}catch(e){msg(e.toString());}}
  }

  Future<void> addCost(Map<String,Object?> order) async{
    final id=order['id'] as int;
    String category='energy',basis='direct';
    final description=TextEditingController(),amount=TextEditingController();
    const cats={'energy':('كهرباء / طاقة','Electricity / energy','Électricité / énergie'),'water':('مياه','Water','Eau'),'fuel':('غاز / وقود','Gas / fuel','Gaz / carburant'),'packaging':('تغليف','Packaging','Emballage'),'maintenance':('صيانة','Maintenance','Maintenance'),'rent':('إيجار','Rent','Loyer'),'license':('رخص','Licenses','Licences'),'tax':('رسوم / ضرائب إنتاج','Production fees / taxes','Frais / taxes de production'),'transport':('نقل','Transport','Transport'),'other':('أخرى','Other','Autre')};
    final ok=await showDialog<bool>(context:context,builder:(c)=>StatefulBuilder(builder:(c,ss)=>AlertDialog(
      title:Text(tr('إضافة مصروف إنتاج','Add production cost','Ajouter un coût de production')),
      content:Column(mainAxisSize:MainAxisSize.min,children:[
        DropdownButtonFormField<String>(value:category,decoration:InputDecoration(labelText:tr('نوع المصروف','Cost category','Catégorie')),items:cats.entries.map((e)=>DropdownMenuItem(value:e.key,child:Text(tr(e.value.$1,e.value.$2,e.value.$3)))).toList(),onChanged:(v)=>ss(()=>category=v??'energy')),
        TextField(controller:description,decoration:InputDecoration(labelText:tr('وصف المصروف','Description','Description'))),
        TextField(controller:amount,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr('المبلغ','Amount','Montant'))),
        DropdownButtonFormField<String>(value:basis,decoration:InputDecoration(labelText:tr('أساس التوزيع','Allocation basis','Base de répartition')),items:[DropdownMenuItem(value:'direct',child:Text(tr('مباشر على هذه الدفعة','Direct to this batch','Direct'))),DropdownMenuItem(value:'machine_hours',child:Text(tr('ساعات تشغيل','Machine hours','Heures machine'))),DropdownMenuItem(value:'labor_hours',child:Text(tr('ساعات العمل','Labor hours','Heures de travail'))),DropdownMenuItem(value:'area',child:Text(tr('المساحة','Area','Surface'))),DropdownMenuItem(value:'production_quantity',child:Text(tr('كمية الإنتاج','Production quantity','Quantité produite')))],onChanged:(v)=>ss(()=>basis=v??'direct')),
      ]),
      actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:Text(tr('إلغاء','Cancel','Annuler'))),FilledButton(onPressed:()=>Navigator.pop(c,true),child:Text(tr('إضافة','Add','Ajouter')))],
    )));
    if(ok==true){try{await db.addManufacturingCost(orderId:id,category:category,description:description.text,amountMinor:moneyMinor(amount.text),userId:widget.userId,allocationBasis:basis);msg(tr('تم تسجيل المصروف. أعد إدخاله ضمن تكاليف اعتماد الإنتاج.','Cost recorded. Include it in final production costs when completing the order.','Coût enregistré. Incluez-le au coût final.'));}catch(e){msg(e.toString());}}
    description.dispose();amount.dispose();
  }

  Future<void> finish(Map<String,Object?> order) async{
    final id=order['id'] as int,materials=await db.listManufacturingOrderMaterials(id);
    final output=TextEditingController(text:order['planned_quantity'].toString()),labor=TextEditingController(text:'0'),energy=TextEditingController(text:'0'),overhead=TextEditingController(text:'0');
    final actual=<int,TextEditingController>{};
    for(final m in materials){actual[m['component_product_id'] as int]=TextEditingController(text:m['issued_quantity_base'].toString());}
    final ok=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(
      title:Text(tr('تسجيل الإنتاج الفعلي','Record actual production','Saisir production réelle')),
      content:SizedBox(width:450,child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        TextField(controller:output,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr('الكمية الجيدة المنتجة','Good output quantity','Quantité conforme produite'))),
        const Divider(),
        ...materials.map((m)=>TextField(controller:actual[m['component_product_id'] as int],keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:m['product_name'].toString()+' · '+m['base_unit_name'].toString()+' (issued '+m['issued_quantity_base'].toString()+')'))),
        TextField(controller:labor,keyboardType:TextInputType.number,decoration:InputDecoration(labelText:tr('تكلفة الأجور','Direct labor cost','Coût de la main-d’œuvre'))),
        TextField(controller:energy,keyboardType:TextInputType.number,decoration:InputDecoration(labelText:tr('تكلفة الطاقة','Energy cost','Coût énergie'))),
        TextField(controller:overhead,keyboardType:TextInputType.number,decoration:InputDecoration(labelText:tr('المصاريف الصناعية الأخرى','Other overhead','Autres frais indirects'))),
      ]))),
      actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:Text(tr('إلغاء','Cancel','Annuler'))),FilledButton(onPressed:()=>Navigator.pop(c,true),child:Text(tr('اعتماد الإنتاج وإدخاله للمخزن','Post finished goods','Valider et stocker')))],
    ));
    if(ok==true){try{final used=<int,double>{};for(final e in actual.entries){used[e.key]=double.tryParse(e.value.text.replaceAll(',','.'))??-1;}await db.completeManufacturingOrder(orderId:id,goodOutputQuantity:double.tryParse(output.text.replaceAll(',','.'))??0,actualConsumptionBase:used,directLaborCostMinor:moneyMinor(labor.text),energyCostMinor:moneyMinor(energy.text),overheadCostMinor:moneyMinor(overhead.text),userId:widget.userId);await refresh();msg(tr('تم إدخال المنتج النهائي إلى مخزن المصنع وظهر ضمن كاشير المبيعات','Finished goods posted to factory stock and sales cashier','Produit fini ajouté au stock usine et à la caisse'));}catch(e){msg(e.toString());}}
    output.dispose();labor.dispose();energy.dispose();overhead.dispose();for(final x in actual.values){x.dispose();}
  }
  @override Widget build(BuildContext context)=>Scaffold(
    appBar:AppBar(title:Text(tr('إدارة التصنيع','Manufacturing','Fabrication')),actions:[IconButton(onPressed:refresh,icon:const Icon(Icons.refresh))]),
    body:loading?const Center(child:CircularProgressIndicator()):RefreshIndicator(onRefresh:refresh,child:ListView(padding:const EdgeInsets.all(12),children:[
      Wrap(spacing:8,runSpacing:8,children:[
        FilledButton.icon(onPressed:newProduct,icon:const Icon(Icons.add_box),label:Text(tr('منتج نهائي جديد','New finished product','Nouveau produit fini'))),
        FilledButton.tonalIcon(onPressed:newRecipe,icon:const Icon(Icons.menu_book),label:Text(tr('وصفة التصنيع','Recipe / BOM','Recette / BOM'))),
        FilledButton.tonalIcon(onPressed:newOrder,icon:const Icon(Icons.precision_manufacturing),label:Text(tr('أمر إنتاج','Production order','Ordre de production'))),
      ]),
      const SizedBox(height:12),Text(tr('الوصفات النشطة','Active recipes','Recettes actives'),style:Theme.of(context).textTheme.titleLarge),
      if(boms.isEmpty)ListTile(title:Text(tr('لا توجد وصفات','No recipes','Aucune recette'))),
      ...boms.map((b)=>ListTile(leading:const Icon(Icons.menu_book),title:Text(b['output_product_name'].toString()),subtitle:Text('V'+b['version'].toString()+' · '+b['standard_output_quantity'].toString()+' '+b['base_unit_name'].toString()))),
      const Divider(),Text(tr('ربحية المنتجات المصنعة','Manufactured product profitability','Rentabilité des produits fabriqués'),style:Theme.of(context).textTheme.titleLarge),
      if(profitability.isEmpty)ListTile(title:Text(tr('لا توجد دفعات إنتاج مكتملة بعد','No completed production batches yet','Aucune production terminée'))),
      ...profitability.map((p)=>Card(child:ListTile(leading:const Icon(Icons.analytics_outlined),title:Text(p['product_name'].toString()),subtitle:Text(tr('إنتاج','Produced','Produit')+': ${p['produced_quantity']} · '+tr('مباع','Sold','Vendu')+': ${p['sold_quantity']} · '+tr('تكلفة الوحدة','Unit cost','Coût unitaire')+': ${(p['average_unit_cost_minor'] as num).toStringAsFixed(0)}'),trailing:Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.end,children:[Text('${p['production_batches']} '+tr('دفعة','batches','lots')),Text(tr('الربح الإجمالي التقديري','Est. gross profit','Marge brute estimée')+': ${((p['estimated_gross_profit_minor'] as num)/1000).toStringAsFixed(2)}')])))),
      const Divider(),Text(tr('أوامر الإنتاج','Production orders','Ordres de production'),style:Theme.of(context).textTheme.titleLarge),
      if(orders.isEmpty)ListTile(title:Text(tr('لا توجد أوامر إنتاج','No production orders','Aucun ordre'))),
      ...orders.map((o)=>Card(child:ListTile(leading:const Icon(Icons.factory),title:Text(o['order_no'].toString()+' · '+o['output_product_name'].toString()),subtitle:Text(o['status'].toString()+' · '+tr('المطلوب','Planned','Prévu')+': '+o['planned_quantity'].toString()+' · '+tr('الناتج','Produced','Produit')+': '+o['actual_good_quantity'].toString()),trailing:PopupMenuButton<String>(onSelected:(v){if(v=='team')assignTeam(o);if(v=='cost')addCost(o);if(v=='finish'&&o['status']=='materials_issued')finish(o);},itemBuilder:(c)=>[PopupMenuItem(value:'team',child:Text(tr('تحديد الطباخ والمساعدين','Assign cook and assistants','Affecter équipe'))),PopupMenuItem(value:'cost',child:Text(tr('إضافة مصروف إنتاج','Add production cost','Ajouter un coût'))),if(o['status']=='materials_issued')PopupMenuItem(value:'finish',child:Text(tr('تسجيل الإنتاج الفعلي','Record actual output','Saisir production réelle')))],icon:const Icon(Icons.more_vert))))),
    ])),
  );
}
