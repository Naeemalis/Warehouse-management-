import 'package:flutter/material.dart';
import 'data/access_control.dart';
import 'data/market_analytics_database.dart';
import 'data/wms_database.dart';

class ProductMarketAnalyticsScreen extends StatefulWidget {
  const ProductMarketAnalyticsScreen({
    super.key,
    required this.language,
    required this.user,
  });

  final String language;
  final Map<String, Object?> user;

  @override
  State<ProductMarketAnalyticsScreen> createState() =>
      _ProductMarketAnalyticsScreenState();
}

class _ProductMarketAnalyticsScreenState
    extends State<ProductMarketAnalyticsScreen> {
  final WmsDatabase db = WmsDatabase.instance;
  bool loading = true;
  String? error;
  bool canManageCompetitors = false;
  bool canManageDemand = false;
  bool canManageDecisions = false;
  bool canViewConfidential = false;
  DateTime start = DateTime.now().subtract(const Duration(days: 29));
  DateTime end = DateTime.now();
  List<Map<String, Object?>> performance = [];
  List<Map<String, Object?>> competitors = [];
  List<Map<String, Object?>> competitorPrices = [];
  List<Map<String, Object?>> competitorBranches = [];
  List<Map<String, Object?>> competitorProducts = [];
  List<Map<String, Object?>> competitorAvailability = [];
  List<Map<String, Object?>> demand = [];
  List<Map<String, Object?>> unfulfilled = [];
  List<Map<String, Object?>> opportunities = [];
  List<Map<String, Object?>> areas = [];
  List<Map<String, Object?>> products = [];
  List<Map<String, Object?>> marketSuppliers = [];
  List<Map<String, Object?>> supplierTerms = [];
  List<Map<String, Object?>> landedCostScenarios = [];
  Map<String, Object?>? latestShare;

  int get userId => (widget.user['id'] as num).toInt();
  bool get rtl => widget.language == 'ar';

  String tr(String ar, String en, String fr) =>
      widget.language == 'ar' ? ar : (widget.language == 'fr' ? fr : en);

  String dateText(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';

  String money(Object? value) {
    if (value == null) return '—';
    return ((value as num).toDouble() / 100).toStringAsFixed(2);
  }

  String quantity(Object? value) =>
      value == null ? '0' : (value as num).toStringAsFixed(2).replaceAll(RegExp(r'\.00$'), '');

  @override
  void initState() {
    super.initState();
    refresh();
  }

  Future<void> refresh() async {
    if (mounted) setState(() { loading = true; error = null; });
    try {
      final permissions = await Future.wait([
        db.userHasPermission(userId, 'market.analytics.view'),
        db.userHasPermission(userId, 'market.competitors.manage'),
        db.userHasPermission(userId, 'market.demand.manage'),
        db.userHasPermission(userId, 'market.decisions.manage'),
        db.userHasPermission(userId, 'competitor_confidential_view'),
      ]);
      if (!permissions[0]) {
        if (mounted) setState(() {
          loading = false;
          error = tr('ليس لديك إذن الاطلاع على تحليل السوق.',
            'You do not have permission to view market analytics.',
            'Vous n’avez pas l’autorisation de consulter l’analyse du marché.');
        });
        return;
      }
      final results = await Future.wait([
        db.productMarketPerformance(
          userId: userId, periodStart: dateText(start), periodEnd: dateText(end)),
        db.listCompetitors(userId: userId),
        db.listCompetitorPriceObservations(userId: userId),
        db.listCompetitorBranches(userId: userId),
        db.listCompetitorProductsForUser(userId: userId),
        db.listCompetitorAvailabilityObservations(userId: userId),
        db.listMarketDemandObservations(userId: userId),
        db.listUnfulfilledDemand(userId: userId),
        db.listGrowthOpportunities(userId: userId),
        db.listMarketAreas(userId: userId),
        db.listProducts(),
        permissions[2] ? db.listMarketSuppliers(userId:userId) : Future.value(<Map<String,Object?>>[]),
        permissions[2] ? db.listSupplierProductTerms(userId:userId) : Future.value(<Map<String,Object?>>[]),
        db.listLandedCostScenarios(userId:userId),
      ]);
      if (!mounted) return;
      setState(() {
        canManageCompetitors = permissions[1];
        canManageDemand = permissions[2];
        canManageDecisions = permissions[3];
        canViewConfidential = permissions[4];
        performance = results[0] as List<Map<String, Object?>>;
        competitors = results[1] as List<Map<String, Object?>>;
        competitorPrices = results[2] as List<Map<String, Object?>>;
        competitorBranches = results[3] as List<Map<String, Object?>>;
        competitorProducts = results[4] as List<Map<String, Object?>>;
        competitorAvailability = results[5] as List<Map<String, Object?>>;
        demand = results[6] as List<Map<String, Object?>>;
        unfulfilled = results[7] as List<Map<String, Object?>>;
        opportunities = results[8] as List<Map<String, Object?>>;
        areas = results[9] as List<Map<String, Object?>>;
        products = results[10] as List<Map<String, Object?>>;
        marketSuppliers = results[11] as List<Map<String, Object?>>;
        supplierTerms = results[12] as List<Map<String, Object?>>;
        landedCostScenarios = results[13] as List<Map<String, Object?>>;
        loading = false;
      });
    } catch (e) {
      if (mounted) setState(() { error = e.toString(); loading = false; });
    }
  }

  Future<void> choosePeriod() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 365)),
      initialDateRange: DateTimeRange(start: start, end: end),
    );
    if (picked == null) return;
    setState(() { start = picked.start; end = picked.end; });
    await refresh();
  }

  Future<void> addCompetitor() async {
    if (!canManageCompetitors) return;
    final name = TextEditingController();
    final phone = TextEditingController();
    final website = TextEditingController();
    String type = 'direct';
    bool confidential = false;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setDialog) => AlertDialog(
        title: Text(tr('إضافة منافس','Add competitor','Ajouter un concurrent')),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: name, decoration: InputDecoration(labelText: tr('اسم المنافس','Competitor name','Nom du concurrent'))),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            value: type,
            decoration: InputDecoration(labelText: tr('نوع المنافس','Competitor type','Type de concurrent')),
            items: [
              DropdownMenuItem(value:'direct',child:Text(tr('مباشر','Direct','Direct'))),
              DropdownMenuItem(value:'indirect',child:Text(tr('غير مباشر','Indirect','Indirect'))),
              DropdownMenuItem(value:'online',child:Text(tr('إلكتروني','Online','En ligne'))),
              DropdownMenuItem(value:'wholesale',child:Text(tr('جملة','Wholesale','Grossiste'))),
              DropdownMenuItem(value:'retail',child:Text(tr('تجزئة','Retail','Détail'))),
              DropdownMenuItem(value:'other',child:Text(tr('أخرى','Other','Autre'))),
            ],
            onChanged: (v) => setDialog(() => type = v ?? 'direct'),
          ),
          const SizedBox(height: 10),
          TextField(controller: phone, keyboardType: TextInputType.phone,
            decoration: InputDecoration(labelText: tr('الهاتف (اختياري)','Phone (optional)','Téléphone (facultatif)'))),
          const SizedBox(height: 10),
          TextField(controller: website,
            decoration: InputDecoration(labelText: tr('الموقع (اختياري)','Website (optional)','Site web (facultatif)'))),
          if (canViewConfidential)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: confidential,
              title: Text(tr('بيانات سرية','Confidential record','Donnée confidentielle')),
              onChanged: (v) => setDialog(() => confidential = v ?? false),
            ),
        ])),
        actions: [
          TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),
          FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('حفظ','Save','Enregistrer'))),
        ],
      )),
    );
    if (saved == true) {
      if (name.text.trim().isEmpty) {
        _message(tr('اسم المنافس مطلوب','Competitor name is required','Le nom du concurrent est obligatoire'));
      } else {
        try {
          await db.saveCompetitor(
            userId:userId,name:name.text,competitorType:type,
            phone:phone.text,website:website.text,isConfidential:confidential);
          await refresh();
        } catch (e) { _message(e.toString()); }
      }
    }
    name.dispose(); phone.dispose(); website.dispose();
  }

  Future<void> addCompetitorPrice() async {
    if (!canManageCompetitors || competitors.isEmpty || products.isEmpty) return;
    final externalName = TextEditingController();
    final price = TextEditingController();
    final quantity = TextEditingController(text:'1');
    final currency = TextEditingController(text:'DJF');
    int competitorId = (competitors.first['id'] as num).toInt();
    int productId = (products.first['id'] as num).toInt();
    int? branchId;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setDialog) => AlertDialog(
        title: Text(tr('تسجيل سعر منافس','Record competitor price','Enregistrer un prix concurrent')),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          DropdownButtonFormField<int>(
            value:competitorId,
            decoration:InputDecoration(labelText:tr('المنافس','Competitor','Concurrent')),
            items:competitors.map((c)=>DropdownMenuItem(
              value:(c['id'] as num).toInt(),child:Text(c['name'].toString()))).toList(),
            onChanged:(v)=>setDialog(() { competitorId=v??competitorId; branchId=null; }),
          ),
          const SizedBox(height:10),
          DropdownButtonFormField<int?>(
            value:branchId,
            decoration:InputDecoration(labelText:tr('الفرع (اختياري)','Branch (optional)','Succursale (facultatif)')),
            items:[DropdownMenuItem<int?>(value:null,child:Text(tr('غير محدد','Unspecified','Non précisée'))),
              ...competitorBranches.where((b)=>(b['competitor_id'] as num).toInt()==competitorId).map((b)=>DropdownMenuItem<int?>(value:(b['id'] as num).toInt(),child:Text(b['branch_name']??b['address']??'Branch')))],
            onChanged:(v)=>setDialog(()=>branchId=v),
          ),
          const SizedBox(height:10),
          DropdownButtonFormField<int>(
            value:productId,
            decoration:InputDecoration(labelText:tr('الصنف المقارن في نظامنا','Matching internal product','Produit interne correspondant')),
            items:products.map((p)=>DropdownMenuItem(
              value:(p['id'] as num).toInt(),child:Text(p['name'].toString()))).toList(),
            onChanged:(v)=>setDialog(()=>productId=v??productId),
          ),
          const SizedBox(height:10),
          TextField(controller:externalName,decoration:InputDecoration(labelText:tr('اسم المنتج لدى المنافس','Competitor product name','Nom du produit concurrent'))),
          const SizedBox(height:10),
          TextField(controller:price,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr('السعر','Price','Prix'))),
          const SizedBox(height:10),
          TextField(controller:quantity,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr('الكمية التي يشملها السعر بوحدة الأساس','Quantity in internal base units','Quantité en unité de base interne'))),
          const SizedBox(height:10),
          TextField(controller:currency,decoration:InputDecoration(labelText:tr('رمز العملة','Currency code','Code devise'))),
        ])),
        actions:[
          TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),
          FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('تسجيل السعر','Record price','Enregistrer le prix'))),
        ],
      )),
    );
    if (saved == true) {
      final parsedPrice = double.tryParse(price.text.replaceAll(',','.'));
      final parsedQuantity = double.tryParse(quantity.text.replaceAll(',','.'));
      final selected = products.firstWhere((p)=>(p['id'] as num).toInt()==productId);
      if (externalName.text.trim().isEmpty || parsedPrice == null || parsedPrice < 0 ||
          parsedQuantity == null || parsedQuantity <= 0 || currency.text.trim().isEmpty) {
        _message(tr('راجع اسم المنتج والسعر والكمية والعملة.','Check product name, price, quantity and currency.','Vérifiez le nom, le prix, la quantité et la devise.'));
      } else {
        try {
          final competitorProductId = await db.saveCompetitorProduct(
            userId:userId,competitorId:competitorId,internalProductId:productId,
            externalProductName:externalName.text.trim(),
            observedUnitName:selected['base_unit_name']?.toString(),
            quantityInInternalBase:parsedQuantity);
          await db.recordCompetitorPrice(
            userId:userId,competitorProductId:competitorProductId,branchId:branchId,
            priceMinor:(parsedPrice*100).round(),currencyCode:currency.text.trim().toUpperCase(),
            observedQuantityInInternalBase:parsedQuantity,
            observedAt:DateTime.now().toIso8601String());
          await refresh();
        } catch (e) { _message(e.toString()); }
      }
    }
    externalName.dispose(); price.dispose(); quantity.dispose(); currency.dispose();
  }

  Future<void> addCompetitorBranch() async {
    if(!canManageCompetitors||competitors.isEmpty)return;
    int competitorId=(competitors.first['id'] as num).toInt();
    int? areaId;
    final branchName=TextEditingController();
    final address=TextEditingController();
    final saved=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(
      builder:(ctx,setDialog)=>AlertDialog(
        title:Text(tr('إضافة فرع منافس','Add competitor branch','Ajouter une succursale concurrente')),
        content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
          DropdownButtonFormField<int>(
            value:competitorId,
            decoration:InputDecoration(labelText:tr('المنافس','Competitor','Concurrent')),
            items:competitors.map((c)=>DropdownMenuItem(value:(c['id'] as num).toInt(),child:Text(c['name'].toString()))).toList(),
            onChanged:(v)=>setDialog(()=>competitorId=v??competitorId)),
          const SizedBox(height:10),
          TextField(controller:branchName,decoration:InputDecoration(labelText:tr('اسم الفرع','Branch name','Nom de la succursale'))),
          const SizedBox(height:10),
          TextField(controller:address,decoration:InputDecoration(labelText:tr('العنوان','Address','Adresse'))),
          const SizedBox(height:10),
          DropdownButtonFormField<int?>(
            value:areaId,
            decoration:InputDecoration(labelText:tr('منطقة السوق (اختياري)','Market area (optional)','Zone de marché (facultatif)')),
            items:[DropdownMenuItem<int?>(value:null,child:Text(tr('غير محددة','Unspecified','Non précisée'))),
              ...areas.map((a)=>DropdownMenuItem<int?>(value:(a['id'] as num).toInt(),child:Text(a['name'].toString())))],
            onChanged:(v)=>setDialog(()=>areaId=v)),
        ])),
        actions:[
          TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),
          FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('حفظ الفرع','Save branch','Enregistrer'))),
        ],
      )));
    if(saved==true){
      if(branchName.text.trim().isEmpty&&address.text.trim().isEmpty){
        _message(tr('أدخل اسم الفرع أو عنوانه.','Enter a branch name or address.','Saisissez un nom ou une adresse.'));
      }else{
        try{
          await db.saveCompetitorBranch(userId:userId,competitorId:competitorId,
            areaId:areaId,branchName:branchName.text,address:address.text);
          await refresh();
        }catch(e){_message(e.toString());}
      }
    }
    branchName.dispose();address.dispose();
  }

  Future<void> addCompetitorAvailability() async {
    if(!canManageCompetitors||competitorProducts.isEmpty)return;
    int productId=(competitorProducts.first['id'] as num).toInt();
    int? branchId;
    String status='available';
    final confidence=TextEditingController(text:'80');
    final notes=TextEditingController();
    final saved=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(
      builder:(ctx,setDialog)=>AlertDialog(
        title:Text(tr('تسجيل توفر صنف لدى منافس','Record competitor product availability','Enregistrer la disponibilité concurrente')),
        content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
          DropdownButtonFormField<int>(
            value:productId,
            decoration:InputDecoration(labelText:tr('منتج المنافس','Competitor product','Produit concurrent')),
            items:competitorProducts.map((p)=>DropdownMenuItem(value:(p['id'] as num).toInt(),
              child:Text('${p['competitor_name']} — ${p['external_product_name']}'))).toList(),
            onChanged:(v)=>setDialog(() { productId=v??productId; branchId=null; })),
          const SizedBox(height:10),
          DropdownButtonFormField<int?>(
            value:branchId,
            decoration:InputDecoration(labelText:tr('الفرع (اختياري)','Branch (optional)','Succursale (facultatif)')),
            items:[DropdownMenuItem<int?>(value:null,child:Text(tr('كل الفروع / غير محدد','All branches / unspecified','Toutes / non précisée'))),
              ...competitorBranches.where((b)=>(b['competitor_id'] as num).toInt()==(competitorProducts.firstWhere((p)=>(p['id'] as num).toInt()==productId)['competitor_id'] as num).toInt()).map((b)=>DropdownMenuItem<int?>(value:(b['id'] as num).toInt(),
                child:Text('${b['competitor_name']} — ${b['branch_name']??b['address']??'Branch'}')))],
            onChanged:(v)=>setDialog(()=>branchId=v)),
          const SizedBox(height:10),
          DropdownButtonFormField<String>(
            value:status,
            decoration:InputDecoration(labelText:tr('حالة التوفر','Availability status','État de disponibilité')),
            items:[
              DropdownMenuItem(value:'available',child:Text(tr('متوفر','Available','Disponible'))),
              DropdownMenuItem(value:'low_stock',child:Text(tr('كمية قليلة','Low stock','Stock faible'))),
              DropdownMenuItem(value:'out_of_stock',child:Text(tr('نافد','Out of stock','Rupture de stock'))),
              DropdownMenuItem(value:'unknown',child:Text(tr('غير معروف','Unknown','Inconnu'))),
            ],
            onChanged:(v)=>setDialog(()=>status=v??'unknown')),
          const SizedBox(height:10),
          TextField(controller:confidence,keyboardType:TextInputType.number,
            decoration:InputDecoration(labelText:tr('الثقة 0–100','Confidence 0–100','Confiance 0–100'))),
          const SizedBox(height:10),
          TextField(controller:notes,maxLines:2,
            decoration:InputDecoration(labelText:tr('المصدر أو الملاحظات','Source or notes','Source ou notes'))),
        ])),
        actions:[
          TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),
          FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('تسجيل الحالة','Record status','Enregistrer'))),
        ],
      )));
    if(saved==true){
      final score=int.tryParse(confidence.text);
      if(score==null||score<0||score>100){
        _message(tr('درجة الثقة يجب أن تكون بين 0 و100.','Confidence must be between 0 and 100.','La confiance doit être comprise entre 0 et 100.'));
      }else{
        try{
          await db.recordCompetitorAvailability(userId:userId,competitorProductId:productId,
            branchId:branchId,availabilityStatus:status,
            observedAt:DateTime.now().toIso8601String(),confidenceScore:score,notes:notes.text);
          await refresh();
        }catch(e){_message(e.toString());}
      }
    }
    confidence.dispose();notes.dispose();
  }

  Future<void> addArea() async {
    if (!canManageDemand) return;
    final name = TextEditingController();
    String type = 'city';
    final saved = await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(
      builder:(ctx,setDialog)=>AlertDialog(
        title:Text(tr('إضافة منطقة سوق','Add market area','Ajouter une zone de marché')),
        content:Column(mainAxisSize:MainAxisSize.min,children:[
          TextField(controller:name,decoration:InputDecoration(labelText:tr('اسم المنطقة','Area name','Nom de la zone'))),
          const SizedBox(height:10),
          DropdownButtonFormField<String>(
            value:type,
            items:[
              DropdownMenuItem(value:'country',child:Text(tr('دولة','Country','Pays'))),
              DropdownMenuItem(value:'city',child:Text(tr('مدينة','City','Ville'))),
              DropdownMenuItem(value:'district',child:Text(tr('مديرية','District','District'))),
              DropdownMenuItem(value:'neighborhood',child:Text(tr('حي','Neighborhood','Quartier'))),
              DropdownMenuItem(value:'other',child:Text(tr('أخرى','Other','Autre'))),
            ],
            onChanged:(v)=>setDialog(()=>type=v??'city'),
          ),
        ]),
        actions:[
          TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),
          FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('حفظ','Save','Enregistrer'))),
        ],
      )));
    if(saved==true && name.text.trim().isNotEmpty){
      try{
        await db.saveMarketArea(userId:userId,name:name.text.trim(),areaType:type);
        await refresh();
      }catch(e){_message(e.toString());}
    }
    name.dispose();
  }

  Future<void> addDemandObservation() async {
    if (!canManageDemand || areas.isEmpty || products.isEmpty) return;
    int productId=(products.first['id'] as num).toInt();
    int areaId=(areas.first['id'] as num).toInt();
    String observationType='observed';
    final quantityController=TextEditingController();
    final confidenceController=TextEditingController(text:'70');
    final saved=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(
      builder:(ctx,setDialog)=>AlertDialog(
        title:Text(tr('تسجيل احتياج السوق','Record market demand','Enregistrer la demande du marché')),
        content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
          DropdownButtonFormField<int>(
            value:productId,
            decoration:InputDecoration(labelText:tr('الصنف','Product','Produit')),
            items:products.map((p)=>DropdownMenuItem(value:(p['id'] as num).toInt(),child:Text(p['name'].toString()))).toList(),
            onChanged:(v)=>setDialog(()=>productId=v??productId)),
          const SizedBox(height:10),
          DropdownButtonFormField<int>(
            value:areaId,
            decoration:InputDecoration(labelText:tr('المنطقة','Area','Zone')),
            items:areas.map((a)=>DropdownMenuItem(value:(a['id'] as num).toInt(),child:Text(a['name'].toString()))).toList(),
            onChanged:(v)=>setDialog(()=>areaId=v??areaId)),
          const SizedBox(height:10),
          DropdownButtonFormField<String>(
            value:observationType,
            decoration:InputDecoration(labelText:tr('نوع البيانات','Observation type','Type d’observation')),
            items:[
              DropdownMenuItem(value:'observed',child:Text(tr('مرصود فعلياً','Observed','Observée'))),
              DropdownMenuItem(value:'surveyed',child:Text(tr('استبيان ميداني','Surveyed','Enquête'))),
              DropdownMenuItem(value:'estimated',child:Text(tr('تقديري','Estimated','Estimée'))),
            ],
            onChanged:(v)=>setDialog(()=>observationType=v??'observed')),
          const SizedBox(height:10),
          TextField(controller:quantityController,keyboardType:const TextInputType.numberWithOptions(decimal:true),
            decoration:InputDecoration(labelText:tr('الطلب خلال آخر 30 يوماً بوحدة الأساس','Demand over last 30 days in base units','Demande sur 30 jours en unité de base'))),
          const SizedBox(height:10),
          TextField(controller:confidenceController,keyboardType:TextInputType.number,
            decoration:InputDecoration(labelText:tr('درجة الثقة من 0 إلى 100','Confidence 0–100','Confiance de 0 à 100'))),
        ])),
        actions:[
          TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),
          FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('حفظ','Save','Enregistrer'))),
        ],
      )));
    if(saved==true){
      final qty=double.tryParse(quantityController.text.replaceAll(',','.'));
      final confidence=int.tryParse(confidenceController.text);
      final product=products.firstWhere((p)=>(p['id'] as num).toInt()==productId);
      if(qty==null||qty<0||confidence==null||confidence<0||confidence>100){
        _message(tr('أدخل كمية ودرجة ثقة صحيحتين.','Enter a valid quantity and confidence score.','Saisissez une quantité et un niveau de confiance valides.'));
      }else{
        try{
          final today=DateTime.now();
          final from=today.subtract(const Duration(days:29));
          await db.saveMarketDemandObservation(
            userId:userId,productId:productId,productName:product['name'].toString(),
            areaId:areaId,observationType:observationType,
            periodStart:dateText(from),periodEnd:dateText(today),
            demandQuantityBase:qty,baseUnitName:product['base_unit_name'].toString(),
            confidenceScore:confidence);
          await refresh();
        }catch(e){_message(e.toString());}
      }
    }
    quantityController.dispose();confidenceController.dispose();
  }

  Future<void> addUnfulfilledDemand() async {
    if(!canManageDemand || products.isEmpty) return;
    int productId=(products.first['id'] as num).toInt();
    int? areaId=areas.isEmpty?null:(areas.first['id'] as num).toInt();
    String reason='out_of_stock';
    final qty=TextEditingController();
    final notes=TextEditingController();
    final saved=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(
      builder:(ctx,setDialog)=>AlertDialog(
        title:Text(tr('تسجيل طلب لم تتم تلبيته','Record unfulfilled demand','Enregistrer une demande non satisfaite')),
        content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
          DropdownButtonFormField<int>(
            value:productId,
            decoration:InputDecoration(labelText:tr('الصنف المطلوب','Requested product','Produit demandé')),
            items:products.map((p)=>DropdownMenuItem(value:(p['id'] as num).toInt(),child:Text(p['name'].toString()))).toList(),
            onChanged:(v)=>setDialog(()=>productId=v??productId)),
          const SizedBox(height:10),
          DropdownButtonFormField<int?>(
            value:areaId,
            decoration:InputDecoration(labelText:tr('المنطقة (اختياري)','Area (optional)','Zone (facultatif)')),
            items:[
              DropdownMenuItem<int?>(value:null,child:Text(tr('غير محددة','Unspecified','Non précisée'))),
              ...areas.map((a)=>DropdownMenuItem<int?>(value:(a['id'] as num).toInt(),child:Text(a['name'].toString()))),
            ],
            onChanged:(v)=>setDialog(()=>areaId=v)),
          const SizedBox(height:10),
          DropdownButtonFormField<String>(
            value:reason,
            decoration:InputDecoration(labelText:tr('سبب عدم التلبية','Reason not fulfilled','Motif de non-satisfaction')),
            items:[
              DropdownMenuItem(value:'out_of_stock',child:Text(tr('نفاد المخزون','Out of stock','Rupture de stock'))),
              DropdownMenuItem(value:'price',child:Text(tr('السعر','Price','Prix'))),
              DropdownMenuItem(value:'not_carried',child:Text(tr('الصنف غير متوفر لدينا','Not carried','Produit non référencé'))),
              DropdownMenuItem(value:'delivery_limit',child:Text(tr('تعذر التوصيل','Delivery limitation','Limite de livraison'))),
              DropdownMenuItem(value:'quality',child:Text(tr('الجودة','Quality','Qualité'))),
              DropdownMenuItem(value:'other',child:Text(tr('أخرى','Other','Autre'))),
            ],
            onChanged:(v)=>setDialog(()=>reason=v??'out_of_stock')),
          const SizedBox(height:10),
          TextField(controller:qty,keyboardType:const TextInputType.numberWithOptions(decimal:true),
            decoration:InputDecoration(labelText:tr('الكمية المطلوبة بوحدة الأساس','Requested quantity in base units','Quantité demandée en unité de base'))),
          const SizedBox(height:10),
          TextField(controller:notes,maxLines:2,decoration:InputDecoration(labelText:tr('ملاحظات (اختياري)','Notes (optional)','Notes (facultatif)'))),
        ])),
        actions:[
          TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),
          FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('حفظ الطلب','Save request','Enregistrer la demande'))),
        ],
      )));
    if(saved==true){
      final quantityValue=double.tryParse(qty.text.replaceAll(',','.'));
      final product=products.firstWhere((p)=>(p['id'] as num).toInt()==productId);
      if(quantityValue==null||quantityValue<=0){
        _message(tr('أدخل كمية أكبر من صفر.','Enter a quantity greater than zero.','Saisissez une quantité supérieure à zéro.'));
      }else{
        try{
          await db.recordUnfulfilledDemand(
            userId:userId,productId:productId,productName:product['name'].toString(),
            areaId:areaId,requestedQuantityBase:quantityValue,
            baseUnitName:product['base_unit_name'].toString(),reasonCode:reason,
            requestDate:dateText(DateTime.now()),notes:notes.text);
          await refresh();
        }catch(e){_message(e.toString());}
      }
    }
    qty.dispose();notes.dispose();
  }

  Future<void> addMarketSizeEstimate() async {
    if(!canManageDemand||areas.isEmpty||products.isEmpty)return;
    int productId=(products.first['id'] as num).toInt();
    int areaId=(areas.first['id'] as num).toInt();
    final totalQty=TextEditingController();
    final marketValue=TextEditingController();
    final currency=TextEditingController(text:'DJF');
    final confidence=TextEditingController(text:'60');
    String method='field_survey';
    final saved=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(
      builder:(ctx,setDialog)=>AlertDialog(
        title:Text(tr('تقدير حجم السوق وحصتنا','Estimate market size and our share','Estimer le marché et notre part')),
        content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
          DropdownButtonFormField<int>(
            value:productId,
            decoration:InputDecoration(labelText:tr('الصنف','Product','Produit')),
            items:products.map((p)=>DropdownMenuItem(value:(p['id'] as num).toInt(),child:Text(p['name'].toString()))).toList(),
            onChanged:(v)=>setDialog(()=>productId=v??productId)),
          const SizedBox(height:10),
          DropdownButtonFormField<int>(
            value:areaId,
            decoration:InputDecoration(labelText:tr('المنطقة','Area','Zone')),
            items:areas.map((a)=>DropdownMenuItem(value:(a['id'] as num).toInt(),child:Text(a['name'].toString()))).toList(),
            onChanged:(v)=>setDialog(()=>areaId=v??areaId)),
          const SizedBox(height:10),
          TextField(controller:totalQty,keyboardType:const TextInputType.numberWithOptions(decimal:true),
            decoration:InputDecoration(labelText:tr('إجمالي طلب السوق بوحدة الأساس للفترة','Total market quantity in base units for period','Volume total du marché en unité de base'))),
          const SizedBox(height:10),
          TextField(controller:marketValue,keyboardType:const TextInputType.numberWithOptions(decimal:true),
            decoration:InputDecoration(labelText:tr('قيمة السوق الإجمالية (اختياري)','Total market value (optional)','Valeur totale du marché (facultatif)'))),
          const SizedBox(height:10),
          TextField(controller:currency,decoration:InputDecoration(labelText:tr('رمز العملة','Currency code','Code devise'))),
          const SizedBox(height:10),
          DropdownButtonFormField<String>(
            value:method,
            decoration:InputDecoration(labelText:tr('طريقة التقدير','Estimation method','Méthode d’estimation')),
            items:[
              DropdownMenuItem(value:'field_survey',child:Text(tr('مسح ميداني','Field survey','Enquête terrain'))),
              DropdownMenuItem(value:'customer_feedback',child:Text(tr('بيانات العملاء','Customer feedback','Retours clients'))),
              DropdownMenuItem(value:'public_report',child:Text(tr('تقرير منشور','Public report','Rapport public'))),
              DropdownMenuItem(value:'internal_estimate',child:Text(tr('تقدير داخلي','Internal estimate','Estimation interne'))),
            ],
            onChanged:(v)=>setDialog(()=>method=v??'field_survey')),
          const SizedBox(height:10),
          TextField(controller:confidence,keyboardType:TextInputType.number,
            decoration:InputDecoration(labelText:tr('درجة الثقة 0–100','Confidence 0–100','Confiance 0–100'))),
        ])),
        actions:[
          TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),
          FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('حساب الحصة','Calculate share','Calculer la part'))),
        ],
      )));
    if(saved==true){
      final q=double.tryParse(totalQty.text.replaceAll(',','.'));
      final value=marketValue.text.trim().isEmpty?null:double.tryParse(marketValue.text.replaceAll(',','.'));
      final confidenceValue=int.tryParse(confidence.text);
      final product=products.firstWhere((p)=>(p['id'] as num).toInt()==productId);
      if(q==null||q<=0||(marketValue.text.trim().isNotEmpty&&(value==null||value<0))||
          confidenceValue==null||confidenceValue<0||confidenceValue>100){
        _message(tr('راجع كمية السوق والقيمة ودرجة الثقة.','Check market quantity, value and confidence.','Vérifiez le volume, la valeur et le niveau de confiance.'));
      }else{
        try{
          await db.saveMarketSizeEstimate(
            userId:userId,productId:productId,areaId:areaId,
            periodStart:dateText(start),periodEnd:dateText(end),
            totalMarketQuantityBase:q,baseUnitName:product['base_unit_name'].toString(),
            totalMarketSalesValueMinor:value==null?null:value*100,
            currencyCode:currency.text.trim().isEmpty?null:currency.text.trim().toUpperCase(),
            estimationMethod:method,confidenceScore:confidenceValue);
          final result=await db.productMarketShare(
            userId:userId,productId:productId,areaId:areaId,
            periodStart:dateText(start),periodEnd:dateText(end));
          if(mounted)setState(()=>latestShare=result);
          await refresh();
        }catch(e){_message(e.toString());}
      }
    }
    totalQty.dispose();marketValue.dispose();currency.dispose();confidence.dispose();
  }


  Future<void> addLandedCostScenario() async {
    if(!canManageDecisions||products.isEmpty)return;
    final scenarioName=TextEditingController(), currency=TextEditingController(text:'DJF'), notes=TextEditingController();
    int? supplierId;
    Map<String,Object?> newItem()=>{'product_id':(products.first['id'] as num).toInt(),
      'quantity':TextEditingController(),'unit_cost':TextEditingController(),
      'weight':TextEditingController(),'volume':TextEditingController()};
    Map<String,Object?> newCharge()=>{'type':'freight','method':'value',
      'amount':TextEditingController(),'description':TextEditingController()};
    final itemRows=<Map<String,Object?>>[newItem()];
    final chargeRows=<Map<String,Object?>>[newCharge()];
    final saved=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(
      builder:(ctx,setDialog)=>AlertDialog(
        title:Text(tr('إنشاء تقدير التكلفة الواصلة','Create landed-cost estimate','Créer une estimation du coût rendu')),
        content:SingleChildScrollView(child:SizedBox(width:520,child:Column(mainAxisSize:MainAxisSize.min,children:[
          TextField(controller:scenarioName,decoration:InputDecoration(labelText:tr('اسم السيناريو','Scenario name','Nom du scénario'))),
          TextField(controller:currency,decoration:InputDecoration(labelText:tr('العملة (مثال DJF)','Currency (e.g. DJF)','Devise (ex. DJF)'))),
          DropdownButtonFormField<int?>(
            value:supplierId,
            decoration:InputDecoration(labelText:tr('المورد (اختياري)','Supplier (optional)','Fournisseur (facultatif)')),
            items:[DropdownMenuItem<int?>(value:null,child:Text(tr('غير محدد','Not specified','Non spécifié'))),
              ...marketSuppliers.map((s)=>DropdownMenuItem<int?>(value:(s['id'] as num).toInt(),child:Text(s['name'].toString())))],
            onChanged:(v)=>setDialog(()=>supplierId=v)),
          const Divider(),
          Align(alignment:AlignmentDirectional.centerStart,child:Text(tr('أصناف الشحنة','Shipment product lines','Articles de l’expédition'),style:Theme.of(context).textTheme.titleMedium)),
          ...itemRows.asMap().entries.map((entry){
            final index=entry.key,row=entry.value;
            return Card(child:Padding(padding:const EdgeInsets.all(8),child:Column(children:[
              Row(children:[Expanded(child:Text(tr('الصنف','Product','Produit')+' '+(index+1).toString())),
                if(itemRows.length>1)IconButton(onPressed:()=>setDialog(()=>itemRows.removeAt(index)),icon:const Icon(Icons.delete_outline))]),
              DropdownButtonFormField<int>(
                value:row['product_id'] as int,
                decoration:InputDecoration(labelText:tr('الصنف','Product','Produit')),
                items:products.map((p)=>DropdownMenuItem(value:(p['id'] as num).toInt(),child:Text(p['name'].toString()))).toList(),
                onChanged:(v)=>setDialog(()=>row['product_id']=v??row['product_id'])),
              TextField(controller:row['quantity'] as TextEditingController,keyboardType:const TextInputType.numberWithOptions(decimal:true),
                decoration:InputDecoration(labelText:tr('الكمية بوحدة الأساس','Quantity in base units','Quantité en unité de base'))),
              TextField(controller:row['unit_cost'] as TextEditingController,keyboardType:const TextInputType.numberWithOptions(decimal:true),
                decoration:InputDecoration(labelText:tr('سعر المورد للوحدة','Supplier unit cost','Coût fournisseur unitaire'))),
              TextField(controller:row['weight'] as TextEditingController,keyboardType:const TextInputType.numberWithOptions(decimal:true),
                decoration:InputDecoration(labelText:tr('الوزن لكل وحدة أساس بالجرام (اختياري)','Weight per base unit in grams (optional)','Poids par unité de base en grammes (facultatif)'))),
              TextField(controller:row['volume'] as TextEditingController,keyboardType:const TextInputType.numberWithOptions(decimal:true),
                decoration:InputDecoration(labelText:tr('الحجم لكل وحدة أساس سم³ (اختياري)','Volume per base unit cm³ (optional)','Volume par unité de base cm³ (facultatif)'))),
            ])));
          }),
          Align(alignment:AlignmentDirectional.centerStart,child:TextButton.icon(
            onPressed:()=>setDialog(()=>itemRows.add(newItem())),icon:const Icon(Icons.add),
            label:Text(tr('إضافة صنف آخر','Add another product','Ajouter un autre produit')))),
          const Divider(),
          Align(alignment:AlignmentDirectional.centerStart,child:Text(tr('مصاريف الشحنة','Shipment charges','Frais d’expédition'),style:Theme.of(context).textTheme.titleMedium)),
          ...chargeRows.asMap().entries.map((entry){
            final index=entry.key,row=entry.value;
            return Card(child:Padding(padding:const EdgeInsets.all(8),child:Column(children:[
              Row(children:[Expanded(child:Text(tr('مصروف','Charge','Frais')+' '+(index+1).toString())),
                if(chargeRows.length>1)IconButton(onPressed:()=>setDialog(()=>chargeRows.removeAt(index)),icon:const Icon(Icons.delete_outline))]),
              DropdownButtonFormField<String>(
                value:row['type'] as String,decoration:InputDecoration(labelText:tr('نوع المصروف','Charge type','Type de frais')),
                items:[
                  DropdownMenuItem(value:'freight',child:Text(tr('الشحن','Freight','Transport'))),
                  DropdownMenuItem(value:'customs',child:Text(tr('الجمارك','Customs','Douane'))),
                  DropdownMenuItem(value:'insurance',child:Text(tr('التأمين','Insurance','Assurance'))),
                  DropdownMenuItem(value:'handling',child:Text(tr('المناولة','Handling','Manutention'))),
                  DropdownMenuItem(value:'other',child:Text(tr('أخرى','Other','Autres')))],
                onChanged:(v)=>setDialog(()=>row['type']=v??'other')),
              TextField(controller:row['amount'] as TextEditingController,keyboardType:const TextInputType.numberWithOptions(decimal:true),
                decoration:InputDecoration(labelText:tr('قيمة المصروف','Charge amount','Montant des frais'))),
              DropdownButtonFormField<String>(
                value:row['method'] as String,decoration:InputDecoration(labelText:tr('طريقة توزيع المصروف','Allocation basis','Base de répartition')),
                items:[
                  DropdownMenuItem(value:'value',child:Text(tr('حسب قيمة البضاعة','By goods value','Selon la valeur'))),
                  DropdownMenuItem(value:'weight',child:Text(tr('حسب الوزن','By weight','Selon le poids'))),
                  DropdownMenuItem(value:'volume',child:Text(tr('حسب الحجم','By volume','Selon le volume'))),
                  DropdownMenuItem(value:'quantity',child:Text(tr('حسب الكمية','By quantity','Selon la quantité'))),
                  DropdownMenuItem(value:'equal',child:Text(tr('بالتساوي','Equal shares','À parts égales')))],
                onChanged:(v)=>setDialog(()=>row['method']=v??'value')),
              TextField(controller:row['description'] as TextEditingController,
                decoration:InputDecoration(labelText:tr('وصف (اختياري)','Description (optional)','Description (facultative)'))),
            ])));
          }),
          Align(alignment:AlignmentDirectional.centerStart,child:TextButton.icon(
            onPressed:()=>setDialog(()=>chargeRows.add(newCharge())),icon:const Icon(Icons.add),
            label:Text(tr('إضافة مصروف آخر','Add another charge','Ajouter un autre frais')))),
          TextField(controller:notes,maxLines:2,decoration:InputDecoration(labelText:tr('ملاحظات','Notes','Notes'))),
          Text(tr('كل الأسعار والمصاريف يجب أن تكون بنفس العملة. هذا تقدير تخطيطي ولا ينشئ توريداً فعلياً.',
            'All prices and charges must use the same currency. This is a planning estimate, not an actual receipt.',
            'Tous les prix et frais doivent utiliser la même devise. Ceci est une estimation, pas une réception réelle.'),
            style:Theme.of(context).textTheme.bodySmall),
        ]))),
        actions:[
          TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),
          FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('حساب وحفظ','Calculate & save','Calculer et enregistrer'))),
        ],
      )));
    if(saved==true){
      double? parse(TextEditingController c)=>c.text.trim().isEmpty?null:double.tryParse(c.text.trim().replaceAll(',','.'));
      try{
        final lines=<Map<String,Object?>>[];
        for(final row in itemRows){
          final qty=parse(row['quantity'] as TextEditingController),cost=parse(row['unit_cost'] as TextEditingController);
          final weight=parse(row['weight'] as TextEditingController),volume=parse(row['volume'] as TextEditingController);
          if(qty==null||qty<=0||cost==null||cost<0||
            ((row['weight'] as TextEditingController).text.trim().isNotEmpty&&(weight==null||weight<=0))||
            ((row['volume'] as TextEditingController).text.trim().isNotEmpty&&(volume==null||volume<=0))){
            throw ArgumentError(tr('تحقق من الكمية وسعر المورد والوزن والحجم.','Check quantity, supplier cost, weight and volume.','Vérifiez quantité, coût fournisseur, poids et volume.'));
          }
          lines.add({'product_id':row['product_id'],'quantity_base':qty,
            'supplier_unit_cost_minor':(cost*100).round(),'weight_grams_per_base':weight,'volume_cm3_per_base':volume});
        }
        final chargeData=<Map<String,Object?>>[];
        for(final row in chargeRows){
          final amount=parse(row['amount'] as TextEditingController);
          if(amount==null||amount<0)throw ArgumentError(tr('أدخل قيمة صحيحة لكل مصروف.','Enter a valid amount for every charge.','Saisissez un montant valide pour chaque frais.'));
          chargeData.add({'charge_type':row['type'],'allocation_method':row['method'],
            'amount_minor':(amount*100).round(),'description':(row['description'] as TextEditingController).text});
        }
        await db.saveLandedCostScenario(userId:userId,scenarioName:scenarioName.text,
          supplierId:supplierId,currencyCode:currency.text,items:lines,charges:chargeData,notes:notes.text);
        await refresh();
      }catch(e){_message(e.toString());}
    }
    scenarioName.dispose();currency.dispose();notes.dispose();
    for(final row in itemRows){for(final key in ['quantity','unit_cost','weight','volume']){(row[key] as TextEditingController).dispose();}}
    for(final row in chargeRows){for(final key in ['amount','description']){(row[key] as TextEditingController).dispose();}}
  }

  Future<void> addSupplierTerms() async {
    if(!canManageDemand||marketSuppliers.isEmpty||products.isEmpty)return;
    int supplierId=(marketSuppliers.first['id'] as num).toInt();
    int productId=(products.first['id'] as num).toInt();
    final leadTime=TextEditingController();
    final minimumQty=TextEditingController();
    final unitCost=TextEditingController();
    final currency=TextEditingController(text:'DJF');
    final validUntil=TextEditingController();
    final notes=TextEditingController();
    final saved=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(
      builder:(ctx,setDialog)=>AlertDialog(
        title:Text(tr('شروط التوريد وعرض المورد','Supplier quote and supply terms','Offre et conditions fournisseur')),
        content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
          DropdownButtonFormField<int>(
            value:supplierId,
            decoration:InputDecoration(labelText:tr('المورد','Supplier','Fournisseur')),
            items:marketSuppliers.map((s)=>DropdownMenuItem(value:(s['id'] as num).toInt(),child:Text(s['name'].toString()))).toList(),
            onChanged:(v)=>setDialog(()=>supplierId=v??supplierId)),
          const SizedBox(height:10),
          DropdownButtonFormField<int>(
            value:productId,
            decoration:InputDecoration(labelText:tr('الصنف','Product','Produit')),
            items:products.map((p)=>DropdownMenuItem(value:(p['id'] as num).toInt(),child:Text(p['name'].toString()))).toList(),
            onChanged:(v)=>setDialog(()=>productId=v??productId)),
          const SizedBox(height:10),
          TextField(controller:leadTime,keyboardType:TextInputType.number,
            decoration:InputDecoration(labelText:tr('مدة التوريد بالأيام','Lead time in days','Délai de livraison en jours'))),
          const SizedBox(height:10),
          TextField(controller:minimumQty,keyboardType:const TextInputType.numberWithOptions(decimal:true),
            decoration:InputDecoration(labelText:tr('الحد الأدنى للطلب بوحدة الأساس','Minimum order quantity in base units','Quantité minimale en unité de base'))),
          const SizedBox(height:10),
          TextField(controller:unitCost,keyboardType:const TextInputType.numberWithOptions(decimal:true),
            decoration:InputDecoration(labelText:tr('سعر عرض المورد للوحدة','Supplier quoted unit cost','Coût unitaire proposé'))),
          const SizedBox(height:10),
          TextField(controller:currency,decoration:InputDecoration(labelText:tr('رمز العملة','Currency code','Code devise'))),
          const SizedBox(height:10),
          TextField(controller:validUntil,decoration:InputDecoration(labelText:tr('صلاحية العرض YYYY-MM-DD','Quote valid until YYYY-MM-DD','Offre valable jusqu’au AAAA-MM-JJ'))),
          const SizedBox(height:10),
          TextField(controller:notes,maxLines:2,decoration:InputDecoration(labelText:tr('ملاحظات وشروط إضافية','Notes and other terms','Notes et conditions supplémentaires'))),
        ])),
        actions:[
          TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),
          FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('حفظ الشروط','Save terms','Enregistrer les conditions'))),
        ],
      )));
    if(saved==true){
      final days=leadTime.text.trim().isEmpty?null:int.tryParse(leadTime.text);
      final min=minimumQty.text.trim().isEmpty?null:double.tryParse(minimumQty.text.replaceAll(',','.'));
      final cost=unitCost.text.trim().isEmpty?null:double.tryParse(unitCost.text.replaceAll(',','.'));
      final valid=validUntil.text.trim().isEmpty?null:validUntil.text.trim();
      if((leadTime.text.trim().isNotEmpty&&(days==null||days<0))||
        (minimumQty.text.trim().isNotEmpty&&(min==null||min<=0))||
        (unitCost.text.trim().isNotEmpty&&(cost==null||cost<0))||
        (currency.text.trim().isNotEmpty&&currency.text.trim().length!=3)){
        _message(tr('راجع مدة التوريد والحد الأدنى والتكلفة ورمز العملة.','Check lead time, MOQ, cost and currency code.','Vérifiez le délai, la quantité minimale, le coût et la devise.'));
      }else{
        try{
          await db.saveSupplierProductTerms(userId:userId,supplierId:supplierId,productId:productId,
            leadTimeDays:days,minimumOrderQuantityBase:min,
            quotedUnitCostMinor:cost==null?null:(cost*100).round(),
            currencyCode:currency.text.trim().isEmpty?null:currency.text.trim().toUpperCase(),
            quoteValidUntil:valid,notes:notes.text);
          await refresh();
        }catch(e){_message(e.toString());}
      }
    }
    leadTime.dispose();minimumQty.dispose();unitCost.dispose();currency.dispose();validUntil.dispose();notes.dispose();
  }

  Future<void> addOpportunity() async {
    if(!canManageDecisions)return;
    final title=TextEditingController();
    final description=TextEditingController();
    String priority='medium';
    int? productId=products.isEmpty?null:(products.first['id'] as num).toInt();
    final saved=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(
      builder:(ctx,setDialog)=>AlertDialog(
        title:Text(tr('إضافة فرصة نمو','Add growth opportunity','Ajouter une opportunité de croissance')),
        content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
          TextField(controller:title,decoration:InputDecoration(labelText:tr('عنوان الفرصة','Opportunity title','Titre de l’opportunité'))),
          const SizedBox(height:10),
          DropdownButtonFormField<int?>(
            value:productId,
            decoration:InputDecoration(labelText:tr('الصنف (اختياري)','Product (optional)','Produit (facultatif)')),
            items:[
              DropdownMenuItem<int?>(value:null,child:Text(tr('غير محدد','Not specified','Non spécifié'))),
              ...products.map((p)=>DropdownMenuItem<int?>(value:(p['id'] as num).toInt(),child:Text(p['name'].toString()))),
            ],
            onChanged:(v)=>setDialog(()=>productId=v)),
          const SizedBox(height:10),
          DropdownButtonFormField<String>(
            value:priority,
            decoration:InputDecoration(labelText:tr('الأولوية','Priority','Priorité')),
            items:[
              DropdownMenuItem(value:'low',child:Text(tr('منخفضة','Low','Faible'))),
              DropdownMenuItem(value:'medium',child:Text(tr('متوسطة','Medium','Moyenne'))),
              DropdownMenuItem(value:'high',child:Text(tr('مرتفعة','High','Élevée'))),
              DropdownMenuItem(value:'critical',child:Text(tr('حرجة','Critical','Critique'))),
            ],
            onChanged:(v)=>setDialog(()=>priority=v??'medium')),
          const SizedBox(height:10),
          TextField(controller:description,maxLines:3,decoration:InputDecoration(labelText:tr('الوصف والأدلة','Description and evidence','Description et preuves'))),
        ])),
        actions:[
          TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),
          FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('حفظ','Save','Enregistrer'))),
        ],
      )));
    if(saved==true&&title.text.trim().isNotEmpty){
      try{
        await db.createGrowthOpportunity(userId:userId,productId:productId,
          opportunityType:'other',title:title.text.trim(),description:description.text.trim(),priority:priority);
        await refresh();
      }catch(e){_message(e.toString());}
    }
    title.dispose();description.dispose();
  }

  void _message(String value) {
    if(!mounted)return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(value)));
  }

  Widget _metric(String label,String value,IconData icon) => Card(
    child:Padding(padding:const EdgeInsets.all(14),child:Row(children:[
      Icon(icon,size:28,color:Theme.of(context).colorScheme.primary),
      const SizedBox(width:12),
      Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Text(label,style:Theme.of(context).textTheme.bodySmall),
        const SizedBox(height:4),
        Text(value,style:Theme.of(context).textTheme.titleLarge),
      ])),
    ])));

  Widget _performanceTab() {
    final netSales=performance.fold<double>(0,(v,p)=>v+((p['net_sales_minor'] as num?)?.toDouble()??0));
    final netProfit=performance.fold<double>(0,(v,p)=>v+((p['gross_profit_minor'] as num?)?.toDouble()??0));
    final sold=performance.fold<double>(0,(v,p)=>v+((p['net_sold_base'] as num?)?.toDouble()??0));
    return ListView(padding:const EdgeInsets.all(12),children:[
      OutlinedButton.icon(onPressed:choosePeriod,icon:const Icon(Icons.date_range),
        label:Text('${dateText(start)}  —  ${dateText(end)}')),
      const SizedBox(height:8),
      _metric(tr('صافي المبيعات','Net sales','Ventes nettes'),money(netSales*1),Icons.payments_outlined),
      _metric(tr('إجمالي الربح التقديري','Gross profit (estimated)','Marge brute (estimée)'),money(netProfit),Icons.trending_up),
      _metric(tr('الكمية المباعة','Net quantity sold','Quantité nette vendue'),quantity(sold),Icons.shopping_cart_outlined),
      const SizedBox(height:12),
      Text(tr('أداء الأصناف','Product performance','Performance des produits'),style:Theme.of(context).textTheme.titleLarge),
      const SizedBox(height:8),
      if(performance.isEmpty) Text(tr('لا توجد حركات معتمدة خلال الفترة.','No approved movements in this period.','Aucun mouvement approuvé sur cette période.')),
      ...performance.map((p)=>Card(child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Text(p['name']?.toString()??'—',style:Theme.of(context).textTheme.titleMedium),
        Text('${p['code']??''}  •  ${p['base_unit_name']??''}',style:Theme.of(context).textTheme.bodySmall),
        const Divider(),
        Wrap(spacing:16,runSpacing:8,children:[
          _stat(tr('توريد صافٍ','Net received','Reçu net'),quantity(p['net_received_base'])),
          _stat(tr('مبيعات صافية','Net sales qty','Qté vendue nette'),quantity(p['net_sold_base'])),
          _stat(tr('صرف صافٍ','Net issues','Sorties nettes'),quantity(p['net_issued_base'])),
          _stat(tr('الرصيد الحالي','Current stock','Stock actuel'),quantity(p['current_stock_base'])),
          _stat(tr('قيمة المبيعات','Sales value','Valeur des ventes'),money(p['net_sales_minor'])),
          _stat(tr('الربح الإجمالي','Gross profit','Marge brute'),money(p['gross_profit_minor'])),
        ]),
      ])))),
    ]);
  }

  Widget _stat(String label,String value)=>SizedBox(width:145,child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
    Text(label,style:Theme.of(context).textTheme.bodySmall),
    Text(value,style:const TextStyle(fontWeight:FontWeight.w600)),
  ]));

  Widget _competitorsTab()=>ListView(padding:const EdgeInsets.all(12),children:[
    if(canManageCompetitors) Wrap(spacing:8,runSpacing:8,children:[
      FilledButton.icon(onPressed:addCompetitor,icon:const Icon(Icons.person_add_alt_1),label:Text(tr('إضافة منافس','Add competitor','Ajouter un concurrent'))),
      OutlinedButton.icon(onPressed:competitors.isEmpty||products.isEmpty?null:addCompetitorPrice,icon:const Icon(Icons.price_change),label:Text(tr('تسجيل سعر ومنتج','Record product and price','Enregistrer produit et prix'))),
      OutlinedButton.icon(onPressed:competitors.isEmpty?null:addCompetitorBranch,icon:const Icon(Icons.add_business),label:Text(tr('إضافة فرع منافس','Add competitor branch','Ajouter une succursale'))),
      OutlinedButton.icon(onPressed:competitorProducts.isEmpty?null:addCompetitorAvailability,icon:const Icon(Icons.inventory_2_outlined),label:Text(tr('تسجيل توفر صنف','Record product availability','Enregistrer disponibilité'))),
    ]),
    const SizedBox(height:8),
    Text(tr('المنافسون المسجلون','Recorded competitors','Concurrents enregistrés'),style:Theme.of(context).textTheme.titleLarge),
    if(competitors.isEmpty) Text(tr('لم تسجل بيانات منافسين بعد.','No competitor data recorded yet.','Aucune donnée concurrentielle enregistrée.')),
    ...competitors.map((c)=>Card(child:ListTile(
      leading:const Icon(Icons.storefront_outlined),
      title:Text(c['name'].toString()),
      subtitle:Text('${c['competitor_type']}  •  ${c['branch_count']} ${tr('فروع','branches','succursales')}  •  ${c['product_count']} ${tr('منتجات','products','produits')}'),
      trailing:(c['is_confidential']==1)?const Icon(Icons.lock_outline):null,
    ))),
    if(!canManageCompetitors) Text(tr('تحتاج صلاحية مستقلة لإدارة بيانات المنافسين.','A separate permission is required to manage competitor data.','Une autorisation distincte est requise pour gérer les concurrents.')),
    const Divider(),
    Text(tr('فروع المنافسين','Competitor branches','Succursales concurrentes'),style:Theme.of(context).textTheme.titleLarge),
    if(competitorBranches.isEmpty) Text(tr('لا توجد فروع مسجلة.','No branches recorded.','Aucune succursale enregistrée.')),
    ...competitorBranches.map((b)=>Card(child:ListTile(
      leading:const Icon(Icons.location_on_outlined),
      title:Text('${b['competitor_name']} — ${b['branch_name']??tr('فرع دون اسم','Unnamed branch','Succursale sans nom')}'),
      subtitle:Text('${b['area_name']??''}  •  ${b['address']??''}'),
    ))),
    const Divider(),
    Text(tr('حالة توفر منتجات المنافسين','Competitor product availability','Disponibilité des produits concurrents'),style:Theme.of(context).textTheme.titleLarge),
    if(competitorAvailability.isEmpty) Text(tr('لم تسجل حالات توفر بعد.','No availability observations recorded yet.','Aucune observation de disponibilité enregistrée.')),
    ...competitorAvailability.map((a)=>Card(child:ListTile(
      leading:Icon(a['availability_status']=='available'?Icons.check_circle_outline:
        a['availability_status']=='low_stock'?Icons.warning_amber:
        a['availability_status']=='out_of_stock'?Icons.remove_shopping_cart:Icons.help_outline),
      title:Text('${a['competitor_name']} — ${a['external_product_name']}'),
      subtitle:Text('${a['branch_name']??tr('فرع غير محدد','Branch unspecified','Succursale non précisée')}  •  ${a['observed_at']}  •  ${tr('الثقة','Confidence','Confiance')}: ${a['confidence_score']??'—'}%'),
      trailing:Text(a['availability_status']=='available'?tr('متوفر','Available','Disponible'):
        a['availability_status']=='low_stock'?tr('قليل','Low','Faible'):
        a['availability_status']=='out_of_stock'?tr('نافد','Out','Épuisé'):tr('مجهول','Unknown','Inconnu')),
    ))),
    const Divider(),
    Text(tr('آخر الأسعار المرصودة','Latest observed prices','Derniers prix observés'),style:Theme.of(context).textTheme.titleLarge),
    if(competitorPrices.isEmpty) Text(tr('لا توجد أسعار منافسين مسجلة بعد.','No competitor prices recorded yet.','Aucun prix concurrent enregistré.')),
    ...competitorPrices.map((p)=>Card(child:ListTile(
      leading:const Icon(Icons.price_check_outlined),
      title:Text('${p['internal_product_name']??p['external_product_name']}'),
      subtitle:Text('${p['competitor_name']}  •  ${p['external_product_name']}  •  ${p['observed_at']}'),
      trailing:Text('${money(p['observed_price_minor'])} ${p['currency_code']}'),
    ))),
  ]);

  Widget _demandTab()=>ListView(padding:const EdgeInsets.all(12),children:[
    if(canManageDemand) Wrap(spacing:8,runSpacing:8,children:[
      FilledButton.icon(onPressed:addArea,icon:const Icon(Icons.add_location_alt),label:Text(tr('إضافة منطقة','Add area','Ajouter une zone'))),
      OutlinedButton.icon(onPressed:areas.isEmpty||products.isEmpty?null:addDemandObservation,icon:const Icon(Icons.add_chart),label:Text(tr('تسجيل طلب السوق','Record market demand','Enregistrer la demande'))),
      OutlinedButton.icon(onPressed:products.isEmpty?null:addUnfulfilledDemand,icon:const Icon(Icons.shopping_bag_outlined),label:Text(tr('طلب غير ملبى','Unfulfilled demand','Demande non satisfaite'))),
      OutlinedButton.icon(onPressed:areas.isEmpty||products.isEmpty?null:addMarketSizeEstimate,icon:const Icon(Icons.pie_chart_outline),label:Text(tr('تقدير حجم السوق والحصة','Estimate market size/share','Estimer marché et part'))),
    ]),
    if(latestShare!=null) Card(child:Padding(padding:const EdgeInsets.all(14),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      Text(tr('حصة المؤسسة في السوق','Institution market share','Part de marché de l’institution'),style:Theme.of(context).textTheme.titleMedium),
      const SizedBox(height:8),
      Text(latestShare!['volume_share_percent']==null
        ? tr('لا تتوفر بيانات كافية لحساب الحصة.','Insufficient data to calculate share.','Données insuffisantes pour calculer la part.')
        : '${(latestShare!['volume_share_percent'] as num).toStringAsFixed(2)}%',
        style:Theme.of(context).textTheme.headlineMedium),
      if(latestShare!['value_share_percent']!=null)
        Text(tr('حصة القيمة: ','Value share: ','Part en valeur : ')+
          '${(latestShare!['value_share_percent'] as num).toStringAsFixed(2)}%'),
      Text(tr('هذه حصة تقديرية مرتبطة بالفترة والمنطقة المحددتين، وليست حصة وطنية مؤكدة.',
        'This is an estimate for the selected area and period, not a verified national share.',
        'Cette estimation concerne la zone et la période choisies, pas une part nationale vérifiée.'),
        style:Theme.of(context).textTheme.bodySmall),
    ]))),
    const SizedBox(height:8),
    Text(tr('تقديرات الطلب حسب المنطقة','Demand observations by area','Observations de demande par zone'),style:Theme.of(context).textTheme.titleLarge),
    ...demand.map((d)=>Card(child:ListTile(
      leading:const Icon(Icons.insights_outlined),
      title:Text(d['product_name_snapshot'].toString()),
      subtitle:Text('${d['area_name']??''}  •  ${d['period_start']} — ${d['period_end']}  •  ${d['observation_type']}'),
      trailing:Text('${quantity(d['demand_quantity_base'])} ${d['base_unit_name_snapshot']}'),
    ))),
    const Divider(),
    Text(tr('الطلبات التي لم نتمكن من تلبيتها','Unfulfilled customer demand','Demandes non satisfaites'),style:Theme.of(context).textTheme.titleLarge),
    if(unfulfilled.isEmpty) Text(tr('لا توجد طلبات غير ملباة مسجلة.','No unfulfilled demand recorded.','Aucune demande non satisfaite enregistrée.')),
    ...unfulfilled.map((u)=>Card(child:ListTile(
      leading:const Icon(Icons.hourglass_bottom),
      title:Text(u['product_name_snapshot'].toString()),
      subtitle:Text('${u['area_name']??''}  •  ${u['reason_code']}  •  ${u['request_date']}'),
      trailing:Text(quantity(u['requested_quantity_base'])),
    ))),
  ]);


  Future<void> _showLandedCostBreakdown(int scenarioId) async {
    try{
      final result=await db.loadLandedCostScenarioBreakdown(userId:userId,scenarioId:scenarioId);
      if(!mounted)return;
      final items=result['items'] as List<Map<String,Object?>>, charges=result['charges'] as List<Map<String,Object?>>;
      final scenario=result['scenario'] as Map<String,Object?>;
      await showDialog<void>(context:context,builder:(ctx)=>AlertDialog(
        title:Text(scenario['scenario_name'].toString()),
        content:SizedBox(width:520,child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.start,children:[
          Text(tr('العملة','Currency','Devise')+': '+scenario['currency_code'].toString()),
          const Divider(),
          ...items.map((i)=>ListTile(contentPadding:EdgeInsets.zero,
            title:Text(i['product_name'].toString()),
            subtitle:Text(quantity(i['quantity_base'])+' '+i['base_unit_name'].toString()+' • '+tr('بضاعة','Goods','Marchandise')+': '+money(i['goods_cost_minor'])+' • '+tr('مصاريف موزعة','Allocated charges','Frais répartis')+': '+money(i['allocated_extra_cost_minor'])),
            trailing:Text(money(i['landed_unit_cost_minor'])))),
          const Divider(),
          Text(tr('المصاريف','Charges','Frais'),style:Theme.of(context).textTheme.titleMedium),
          ...charges.map((c)=>ListTile(dense:true,contentPadding:EdgeInsets.zero,
            title:Text(c['charge_type'].toString()+' • '+c['allocation_method'].toString()),trailing:Text(money(c['amount_minor'])))),
          const Divider(),
          Text(tr('إجمالي التكلفة الواصلة','Total landed cost','Coût rendu total')+': '+money(result['landed_total_minor'])+' '+scenario['currency_code'].toString(),
            style:Theme.of(context).textTheme.titleMedium),
        ]))),
        actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:Text(tr('إغلاق','Close','Fermer')))],
      ));
    }catch(e){_message(e.toString());}
  }

  Widget _opportunitiesTab()=>ListView(padding:const EdgeInsets.all(12),children:[
    if(canManageDecisions) Align(alignment:AlignmentDirectional.centerStart,
      child:FilledButton.icon(onPressed:addOpportunity,icon:const Icon(Icons.lightbulb_outline),label:Text(tr('إضافة فرصة نمو','Add opportunity','Ajouter une opportunité')))),
    if(canManageDecisions) Align(alignment:AlignmentDirectional.centerStart,
      child:Padding(padding:const EdgeInsets.only(top:8),child:OutlinedButton.icon(
        onPressed:products.isEmpty?null:addLandedCostScenario,icon:const Icon(Icons.calculate_outlined),
        label:Text(tr('حساب التكلفة الواصلة للاستيراد','Calculate landed import cost','Calculer le coût rendu à l’importation'))))),
    if(canManageDemand) Align(alignment:AlignmentDirectional.centerStart,
      child:Padding(padding:const EdgeInsets.only(top:8),child:OutlinedButton.icon(
        onPressed:marketSuppliers.isEmpty||products.isEmpty?null:addSupplierTerms,
        icon:const Icon(Icons.local_shipping_outlined),
        label:Text(tr('إضافة عرض مورد ومدة توريد','Add supplier quote & lead time','Ajouter une offre fournisseur et un délai'))))),
    const SizedBox(height:8),
    Text(tr('شروط التوريد وعروض الموردين','Supplier quotes and sourcing terms','Offres et conditions fournisseurs'),style:Theme.of(context).textTheme.titleLarge),
    if(!canManageDemand) Text(tr('تحتاج إلى صلاحية إدارة بيانات الطلب والتوريد.','Market demand management permission is required.','L’autorisation de gestion de la demande est requise.')),
    if(canManageDemand&&supplierTerms.isEmpty) Text(tr('لا توجد عروض موردين مسجلة بعد.','No supplier quotes recorded yet.','Aucune offre fournisseur enregistrée.')),
    ...supplierTerms.map((t)=>Card(child:ListTile(
      leading:const Icon(Icons.inventory_2_outlined),
      title:Text('${t['product_name']} — ${t['supplier_name']}'),
      subtitle:Text([
        if(t['lead_time_days']!=null) '${tr('مدة التوريد','Lead time','Délai')}: ${t['lead_time_days']} ${tr('يوم','days','jours')}',
        if(t['minimum_order_quantity_base']!=null) '${tr('الحد الأدنى','MOQ','Minimum')}: ${quantity(t['minimum_order_quantity_base'])} ${t['base_unit_name']??''}',
        if(t['quote_valid_until']!=null) '${tr('صالح حتى','Valid until','Valable jusqu’au')}: ${t['quote_valid_until']}',
        if(t['notes']!=null&&t['notes'].toString().isNotEmpty) t['notes'].toString(),
      ].join('  •  ')),
      trailing:t['quoted_unit_cost_minor']==null?null:Text('${money(t['quoted_unit_cost_minor'])} ${t['currency_code']??''}'),
    ))),
    const Divider(),
    Text(tr('سيناريوهات التكلفة الواصلة','Landed-cost scenarios','Scénarios de coût rendu'),style:Theme.of(context).textTheme.titleLarge),
    if(landedCostScenarios.isEmpty) Text(tr('لا توجد سيناريوهات استيراد مسجلة.','No import scenarios recorded.','Aucun scénario d’importation enregistré.')),
    ...landedCostScenarios.map((s)=>Card(child:ListTile(
      leading:const Icon(Icons.calculate_outlined),
      title:Text(s['scenario_name'].toString()),
      subtitle:Text((s['supplier_name']??tr('مورد غير محدد','Supplier not specified','Fournisseur non précisé')).toString()+' • '+s['item_count'].toString()+' '+tr('أصناف','items','articles')+' • '+s['currency_code'].toString()),
      trailing:Text(money((s['goods_value_minor'] as num)+(s['extra_cost_minor'] as num))),
      onTap:()=>_showLandedCostBreakdown((s['id'] as num).toInt()),
    ))),
    const Divider(),
    Text(tr('فرص النمو المسجلة','Recorded growth opportunities','Opportunités de croissance enregistrées'),style:Theme.of(context).textTheme.titleLarge),
    if(opportunities.isEmpty) Text(tr('لا توجد فرص مسجلة.','No opportunities recorded.','Aucune opportunité enregistrée.')),
    ...opportunities.map((o)=>Card(child:ListTile(
      leading:Icon(Icons.trending_up,color:o['priority']=='critical'||o['priority']=='high'?Colors.orange:Theme.of(context).colorScheme.primary),
      title:Text(o['title'].toString()),
      subtitle:Text('${o['product_name']??tr('جميع الأصناف','All products','Tous les produits')}  •  ${o['area_name']??''}  •  ${o['status']}'),
      trailing:Text(o['priority'].toString()),
    ))),
  ]);

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection:rtl?TextDirection.rtl:TextDirection.ltr,
    child:DefaultTabController(
      length:4,
      child:Scaffold(
      appBar:AppBar(
        title:Text(tr('أداء وتحليل المنتجات والسوق','Product Performance & Market Intelligence','Performance des produits et intelligence de marché')),
        actions:[IconButton(onPressed:refresh,tooltip:tr('تحديث','Refresh','Actualiser'),icon:const Icon(Icons.refresh))],
        bottom:TabBar(isScrollable:true,tabs:[
          Tab(icon:Icon(Icons.analytics_outlined),text:tr('الأداء','Performance','Performance')),
          Tab(icon:Icon(Icons.storefront_outlined),text:tr('المنافسون','Competitors','Concurrents')),
          Tab(icon:Icon(Icons.public_outlined),text:tr('الطلب','Demand','Demande')),
          Tab(icon:Icon(Icons.lightbulb_outline),text:tr('الفرص','Opportunities','Opportunités')),
        ]),
      ),
      body:loading?const Center(child:CircularProgressIndicator())
        :error!=null?Center(child:Padding(padding:const EdgeInsets.all(24),child:Text(error!,textAlign:TextAlign.center)))
        :TabBarView(children:[
          _performanceTab(),_competitorsTab(),_demandTab(),_opportunitiesTab(),
        ]),
      ),
    ),
  );
}


/// Read-only landed-cost detail query used by the product market screen.
/// Kept beside the screen so the UI has an explicit, compile-time database
/// contract. It is planning-only and never posts inventory or supplier balances.
extension ProductMarketLandedCostRead on WmsDatabase {
  Future<Map<String,Object?>> loadLandedCostScenarioBreakdown({
    required int userId,
    required int scenarioId,
  }) async {
    if (!await userHasPermission(userId, 'market.analytics.view')) {
      throw StateError('Permission denied: market.analytics.view');
    }
    final databaseHandle = await database;
    final headers = await databaseHandle.query(
      'landed_cost_scenarios',
      where: 'id=?',
      whereArgs: [scenarioId],
      limit: 1,
    );
    if (headers.isEmpty) throw StateError('Landed-cost scenario not found');

    final items = await databaseHandle.rawQuery("""
      SELECT i.*,p.name AS product_name,p.base_unit_name
      FROM landed_cost_items i
      JOIN products p ON p.id=i.product_id
      WHERE i.scenario_id=?
      ORDER BY i.id
    """, [scenarioId]);
    final charges = await databaseHandle.query(
      'landed_cost_charges',
      where: 'scenario_id=?',
      whereArgs: [scenarioId],
      orderBy: 'id',
    );

    final allocated = <int,int>{
      for (final item in items) item['id'] as int: 0,
    };
    final goods = <int,int>{
      for (final item in items)
        item['id'] as int: ((item['quantity_base'] as num) *
            (item['supplier_unit_cost_minor'] as num)).round(),
    };

    for (final charge in charges) {
      final method = charge['allocation_method'] as String;
      final amount = (charge['amount_minor'] as num).round();
      if (items.isEmpty) {
        if (amount != 0) {
          throw StateError('Cannot allocate a non-zero charge without product lines');
        }
        continue;
      }
      if (method == 'weight' &&
          items.any((item) => item['weight_grams_per_base'] == null)) {
        throw StateError('Weight allocation requires weight per base unit for every product line');
      }
      if (method == 'volume' &&
          items.any((item) => item['volume_cm3_per_base'] == null)) {
        throw StateError('Volume allocation requires volume per base unit for every product line');
      }

      final weights = <int,double>{};
      for (final item in items) {
        final id = item['id'] as int;
        final quantity = (item['quantity_base'] as num).toDouble();
        final basis = switch (method) {
          'value' => goods[id]!.toDouble(),
          'weight' => quantity * (item['weight_grams_per_base'] as num).toDouble(),
          'volume' => quantity * (item['volume_cm3_per_base'] as num).toDouble(),
          'quantity' => quantity,
          'equal' => 1.0,
          _ => throw StateError('Unsupported allocation method: $method'),
        };
        weights[id] = basis;
      }
      final totalBasis = weights.values.fold<double>(0, (sum, value) => sum + value);
      if (totalBasis <= 0) {
        throw StateError('Cannot allocate a charge using $method: allocation basis is zero');
      }

      var remaining = amount;
      for (var index = 0; index < items.length; index++) {
        final id = items[index]['id'] as int;
        final share = index == items.length - 1
            ? remaining
            : (amount * weights[id]! / totalBasis).floor();
        allocated[id] = allocated[id]! + share;
        remaining -= share;
      }
    }

    final breakdown = <Map<String,Object?>>[];
    for (final item in items) {
      final id = item['id'] as int;
      final quantity = (item['quantity_base'] as num).toDouble();
      final goodsCost = goods[id]!;
      final extraCost = allocated[id]!;
      final totalCost = goodsCost + extraCost;
      breakdown.add({
        ...item,
        'goods_cost_minor': goodsCost,
        'allocated_extra_cost_minor': extraCost,
        'landed_total_cost_minor': totalCost,
        'landed_unit_cost_minor': totalCost / quantity,
      });
    }

    final goodsTotal = goods.values.fold<int>(0, (sum, value) => sum + value);
    final extraTotal = charges.fold<int>(
      0, (sum, row) => sum + (row['amount_minor'] as num).round(),
    );
    return {
      'scenario': headers.first,
      'charges': charges,
      'items': breakdown,
      'goods_total_minor': goodsTotal,
      'extra_cost_total_minor': extraTotal,
      'landed_total_minor': goodsTotal + extraTotal,
    };
  }
}
