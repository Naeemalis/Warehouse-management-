import 'package:flutter/material.dart';

import 'data/device_sync_service.dart';

/// Product catalog and permission-gated management backed by the host database.
/// It intentionally has no WmsDatabase dependency and performs no local writes.
class RemoteProductCatalogScreen extends StatefulWidget {
  const RemoteProductCatalogScreen({super.key, required this.language});

  final String language;

  @override
  State<RemoteProductCatalogScreen> createState() =>
      _RemoteProductCatalogScreenState();
}

class _RemoteProductCatalogScreenState extends State<RemoteProductCatalogScreen> {
  final TextEditingController _search = TextEditingController();
  bool _loading = false;
  bool _canManage = false;
  bool _saving = false;
  String? _error;
  List<Map<String, Object?>> _products = [];
  List<Map<String, Object?>> _units = [];
  List<Map<String, Object?>> _aliases = [];
  String? _generatedAt;

  String tr(String ar, String en, String fr) =>
      widget.language == 'ar' ? ar : (widget.language == 'fr' ? fr : en);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final canManage = await DeviceSyncService.instance.canManageRemoteProducts();
      final snapshot =
          await DeviceSyncService.instance.fetchRemoteProductCatalog();
      if (!mounted) return;
      setState(() {
        _canManage = canManage;
        _products = List<Map<String, Object?>>.from(
          snapshot['products'] as List,
        );
        _units = List<Map<String, Object?>>.from(snapshot['units'] as List);
        _aliases = List<Map<String, Object?>>.from(snapshot['aliases'] as List);
        _generatedAt = snapshot['generated_at']?.toString();
      });
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _editProduct({Map<String,Object?>? product}) async {
    if (!_canManage || _saving) return;
    final uid=product?['sync_uid']?.toString();
    final name=TextEditingController(text:product?['name']?.toString()??'');
    final code=TextEditingController(text:product?['code']?.toString()??'');
    final category=TextEditingController(text:product?['category']?.toString()??'');
    final base=TextEditingController(text:product?['base_unit_name']?.toString()??'piece');
    final purchase=TextEditingController(text:(product?['purchase_price_minor']??0).toString());
    final issue=TextEditingController(text:(product?['issue_price_minor']??0).toString());
    final minimum=TextEditingController(text:(product?['min_stock_base']??0).toString());
    final unitLines=TextEditingController(text:product==null
      ? 'piece|1|0|yes'
      : _unitsFor(uid??'').map((x)=>'${x['unit_name']}|${x['factor_to_base']}|${x['sale_price_minor']}|${x['is_purchase_unit']==1?'yes':'no'}').join('\n'));
    final aliases=TextEditingController(text:_aliasesFor(uid??'').join(', '));
    var tracking=product?['tracking_mode']?.toString()??'count';
    final result=await showDialog<Map<String,Object?>>(
      context:context,
      builder:(dialogContext)=>StatefulBuilder(builder:(context,setDialogState)=>AlertDialog(
        title:Text(product==null?tr('إضافة منتج','Add product','Ajouter un produit'):tr('تعديل المنتج','Edit product','Modifier le produit')),
        content:SizedBox(width:520,child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
          TextField(controller:name,decoration:InputDecoration(labelText:tr('اسم المنتج *','Product name *','Nom du produit *'))),
          TextField(controller:code,decoration:InputDecoration(labelText:tr('الرمز','Code','Code'))),
          TextField(controller:category,decoration:InputDecoration(labelText:tr('التصنيف','Category','Catégorie'))),
          TextField(controller:base,decoration:InputDecoration(labelText:tr('وحدة الأساس *','Base unit *','Unité de base *'))),
          const SizedBox(height:8),
          DropdownButtonFormField<String>(value:tracking,decoration:InputDecoration(labelText:tr('طريقة التتبع','Tracking mode','Mode de suivi')),
            items:[DropdownMenuItem(value:'count',child:Text(tr('عدد','Count','Nombre'))),DropdownMenuItem(value:'weight',child:Text(tr('وزن','Weight','Poids'))),DropdownMenuItem(value:'volume',child:Text(tr('حجم','Volume','Volume')))],
            onChanged:(v){if(v!=null)setDialogState(()=>tracking=v);}),
          TextField(controller:purchase,keyboardType:TextInputType.number,decoration:InputDecoration(labelText:tr('سعر الشراء (بالوحدة الصغرى)','Purchase price (minor units)','Prix d’achat (unité mineure)'))),
          TextField(controller:issue,keyboardType:TextInputType.number,decoration:InputDecoration(labelText:tr('سعر الصرف/البيع','Issue / sale price','Prix de sortie / vente'))),
          TextField(controller:minimum,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr('حد إعادة الطلب','Minimum stock','Stock minimum'))),
          const SizedBox(height:10),
          TextField(controller:unitLines,minLines:3,maxLines:6,decoration:InputDecoration(labelText:tr('الوحدات: الاسم | معامل التحويل | سعر البيع | وحدة شراء yes/no','Units: name | conversion factor | sale price | purchase yes/no','Unités : nom | facteur | prix de vente | achat yes/non'),helperText:tr('سطر لكل وحدة. أدرج وحدة الأساس وحدد وحدة شراء واحدة فقط.','One unit per line. Include the base unit and exactly one purchase unit.','Une unité par ligne. Inclure l’unité de base et une seule unité d’achat.'))),
          TextField(controller:aliases,minLines:1,maxLines:3,decoration:InputDecoration(labelText:tr('أسماء بديلة مفصولة بفواصل','Comma-separated aliases','Alias séparés par virgules'))),
        ]))),
        actions:[
          TextButton(onPressed:()=>Navigator.pop(dialogContext),child:Text(tr('إلغاء','Cancel','Annuler'))),
          FilledButton(onPressed:(){
            try{
              final units=<Map<String,Object?>>[];
              for(final line in unitLines.text.split('\n')){
                if(line.trim().isEmpty)continue;
                final parts=line.split('|').map((v)=>v.trim()).toList();
                if(parts.length!=4)throw const FormatException('unit format');
                final factor=double.parse(parts[1]),price=int.parse(parts[2]);
                if(factor<=0||price<0)throw const FormatException('unit values');
                final buy=parts[3].toLowerCase();
                if(buy!='yes'&&buy!='no')throw const FormatException('purchase flag');
                units.add({'unit_name':parts[0],'factor_to_base':factor,'sale_price_minor':price,'is_purchase_unit':buy=='yes'});
              }
              final p=int.parse(purchase.text.trim()),i=int.parse(issue.text.trim()),m=double.parse(minimum.text.trim());
              if(name.text.trim().isEmpty||base.text.trim().isEmpty||units.isEmpty||p<0||i<0||m<0)throw const FormatException('fields');
              Navigator.pop(dialogContext,<String,Object?>{
                'name':name.text.trim(),'code':code.text.trim(),'category':category.text.trim(),
                'base_unit_name':base.text.trim(),'tracking_mode':tracking,
                'purchase_price_minor':p,'issue_price_minor':i,'min_stock_base':m,
                'units':units,'aliases':aliases.text.split(',').map((v)=>v.trim()).where((v)=>v.isNotEmpty).toList(),
              });
            }catch(_){ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(tr('تحقق من الحقول وتنسيق الوحدات.','Check the fields and unit format.','Vérifiez les champs et le format des unités.'))));}
          },child:Text(tr('حفظ','Save','Enregistrer'))),
        ],
      )),
    );
    if(result!=null&&mounted){
      setState(()=>_saving=true);
      try{
        if(uid==null){await DeviceSyncService.instance.createRemoteProduct(result);}
        else{await DeviceSyncService.instance.updateRemoteProduct(uid,result);}
        await _load();
      }catch(error){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(error.toString())));}
      finally{if(mounted)setState(()=>_saving=false);}
    }
    name.dispose();code.dispose();category.dispose();base.dispose();purchase.dispose();issue.dispose();minimum.dispose();unitLines.dispose();aliases.dispose();
  }

  Future<void> _deactivateProduct(String uid) async {
    if(!_canManage||_saving)return;
    final confirmed=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:Text(tr('إيقاف المنتج','Deactivate product','Désactiver le produit')),
      content:Text(tr('سيختفي المنتج من الكتالوج النشط مع الاحتفاظ بسجله التاريخي.','The product will leave the active catalog while its history is preserved.','Le produit sera retiré du catalogue actif, son historique sera conservé.')),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('إيقاف','Deactivate','Désactiver')))],
    ));
    if(confirmed!=true)return;
    setState(()=>_saving=true);
    try{await DeviceSyncService.instance.deactivateRemoteProduct(uid);await _load();}
    catch(error){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(error.toString())));}
    finally{if(mounted)setState(()=>_saving=false);}
  }

  List<Map<String, Object?>> _unitsFor(String productUid) =>
      _units.where((row) => row['product_sync_uid'] == productUid).toList();

  List<String> _aliasesFor(String productUid) => _aliases
      .where((row) => row['product_sync_uid'] == productUid)
      .map((row) => row['alias']?.toString() ?? '')
      .where((value) => value.isNotEmpty)
      .toList();

  List<Map<String, Object?>> get _visibleProducts {
    final query = _search.text.trim().toLowerCase();
    if (query.isEmpty) return _products;
    return _products.where((product) {
      final uid = product['sync_uid']?.toString() ?? '';
      final values = <String>[
        product['name']?.toString() ?? '',
        product['code']?.toString() ?? '',
        product['category']?.toString() ?? '',
        product['base_unit_name']?.toString() ?? '',
        ..._aliasesFor(uid),
        ..._unitsFor(uid).map((unit) => unit['unit_name']?.toString() ?? ''),
      ];
      return values.any((value) => value.toLowerCase().contains(query));
    }).toList();
  }

  String _price(Object? value) {
    if (value == null) return '—';
    return (value as num).toString();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visibleProducts;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                tr('كتالوج منتجات المستودع', 'Warehouse product catalog',
                    'Catalogue des produits'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            IconButton(
              tooltip: tr('تحديث من المضيف', 'Refresh from host',
                  'Actualiser depuis l’hôte'),
              onPressed: _loading ? null : _load,
              icon: const Icon(Icons.refresh),
            ),
            if (_canManage)
              IconButton(
                tooltip: tr('إضافة منتج','Add product','Ajouter un produit'),
                onPressed: _loading || _saving ? null : () => _editProduct(),
                icon: const Icon(Icons.add),
              ),
          ],
        ),
        Text(
          tr('كتالوج مباشر من الهاتف الرئيسي. تُحفظ التعديلات على المضيف فقط ولا تُنشأ نسخة أعمال على هذا الهاتف.',
              'Live host catalog. Changes are written only to the host; no business copy is stored on this device.',
              'Vue en lecture seule des produits approuvés sur l’hôte. Aucune copie métier n’est stockée sur cet appareil.'),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _search,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search),
            hintText: tr('ابحث بالاسم أو الرمز أو الوحدة',
                'Search name, code, or unit',
                'Rechercher nom, code ou unité'),
            isDense: true,
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 8),
        if (_loading) const LinearProgressIndicator(),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        if (!_loading && _error == null)
          Text(
            tr('عدد المنتجات: ', 'Products: ', 'Produits : ') +
                '${visible.length}',
            style: Theme.of(context).textTheme.labelMedium,
          ),
        if (_generatedAt != null)
          Text(
            tr('آخر قراءة من المضيف: ', 'Host snapshot: ',
                    'Instantané de l’hôte : ') +
                _generatedAt!,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        const SizedBox(height: 6),
        Expanded(
          child: _loading && _products.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : visible.isEmpty
                  ? Center(
                      child: Text(_error ??
                          tr('لا توجد منتجات مطابقة',
                              'No matching products', 'Aucun produit trouvé')),
                    )
                  : ListView.builder(
                      itemCount: visible.length,
                      itemBuilder: (context, index) {
                        final product = visible[index];
                        final uid = product['sync_uid']?.toString() ?? '';
                        final units = _unitsFor(uid);
                        final aliases = _aliasesFor(uid);
                        return Card(
                          margin: const EdgeInsets.symmetric(vertical: 4),
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(children:[
                                  Expanded(child:Text(product['name']?.toString()??'',style:Theme.of(context).textTheme.titleSmall)),
                                  if(_canManage) IconButton(tooltip:tr('تعديل','Edit','Modifier'),onPressed:_saving?null:()=>_editProduct(product:product),icon:const Icon(Icons.edit_outlined)),
                                  if(_canManage) IconButton(tooltip:tr('إيقاف','Deactivate','Désactiver'),onPressed:_saving?null:()=>_deactivateProduct(uid),icon:const Icon(Icons.archive_outlined)),
                                ]),
                                const SizedBox(height: 4),
                                Wrap(
                                  spacing: 12,
                                  runSpacing: 4,
                                  children: [
                                    if ((product['code']?.toString() ?? '')
                                        .isNotEmpty)
                                      Text('${tr('الرمز', 'Code', 'Code')}: ${product['code']}'),
                                    if ((product['category']?.toString() ?? '')
                                        .isNotEmpty)
                                      Text('${tr('التصنيف', 'Category', 'Catégorie')}: ${product['category']}'),
                                    Text('${tr('وحدة الأساس', 'Base unit', 'Unité de base')}: ${product['base_unit_name'] ?? ''}'),
                                  ],
                                ),
                                if (units.isNotEmpty) ...[
                                  const Divider(height: 16),
                                  Text(tr('الوحدات والأسعار', 'Units and prices',
                                      'Unités et prix'),
                                      style: Theme.of(context).textTheme.labelMedium),
                                  const SizedBox(height: 4),
                                  ...units.map((unit) => Padding(
                                        padding: const EdgeInsets.symmetric(vertical: 2),
                                        child: Text(
                                          '${unit['unit_name'] ?? ''}  •  ×${unit['factor_to_base'] ?? ''}  •  ${tr('سعر البيع', 'Sale price', 'Prix de vente')}: ${_price(unit['sale_price_minor'])}'
                                          '${unit['is_purchase_unit'] == 1 ? '  •  ${tr('وحدة شراء', 'Purchase unit', 'Unité d’achat')}' : ''}',
                                        ),
                                      )),
                                ],
                                if (aliases.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 6),
                                    child: Text(
                                      '${tr('الأسماء البديلة', 'Aliases', 'Alias')}: ${aliases.join('، ')}',
                                      style: Theme.of(context).textTheme.bodySmall,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
        ),
      ],
    );
  }
}
