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
  List<Map<String,Object?>> products=[],boms=[],orders=[],locations=[];
  bool loading=true;
  String tr(String a,String e,String f)=>language=='fr'?f:(language=='en'?e:a);
  String get language=>widget.language;
  int get currencyScale=>widget.minorDigits==0?1:(widget.minorDigits==1?10:(widget.minorDigits==2?100:1000));
  int moneyMinor(String value)=>((double.tryParse(value.replaceAll(',','.'))??0)*currencyScale).round()*(1000~/currencyScale);
  @override void initState(){super.initState();refresh();}
  Future<void> refresh() async{
    setState(()=>loading=true);
    try{
      final r=await Future.wait([db.listProducts(),db.listManufacturingBoms(),db.listManufacturingOrders(),db.listStockLocations()]);
      if(!mounted)return;
      setState(() { products=r[0]; boms=r[1]; orders=r[2]; locations=r[3]; loading=false; });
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
        DropdownButtonFormField<String>(value:mode,items:const [DropdownMenuItem(value:'count',child:Text('Count')),DropdownMenuItem(value:'weight',child:Text('Weight')),DropdownMenuItem(value:'volume',child:Text('Volume'))],onChanged:(v)=>ss(()=>mode=v??'count')),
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
      const Divider(),Text(tr('أوامر الإنتاج','Production orders','Ordres de production'),style:Theme.of(context).textTheme.titleLarge),
      if(orders.isEmpty)ListTile(title:Text(tr('لا توجد أوامر إنتاج','No production orders','Aucun ordre'))),
      ...orders.map((o)=>Card(child:ListTile(leading:const Icon(Icons.factory),title:Text(o['order_no'].toString()+' · '+o['output_product_name'].toString()),subtitle:Text(o['status'].toString()+' · '+tr('المطلوب','Planned','Prévu')+': '+o['planned_quantity'].toString()+' · '+tr('الناتج','Produced','Produit')+': '+o['actual_good_quantity'].toString()),trailing:o['status']=='materials_issued'?IconButton(onPressed:()=>finish(o),icon:const Icon(Icons.check_circle_outline)):null))),
    ])),
  );
}
