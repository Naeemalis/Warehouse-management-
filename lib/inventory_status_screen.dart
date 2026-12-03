import 'package:flutter/material.dart';
import 'data/hr_operations.dart';
import 'data/wms_database.dart';

class InventoryStatusScreen extends StatefulWidget {
  const InventoryStatusScreen({super.key,required this.language,required this.user});
  final String language;
  final Map<String,Object?> user;
  @override
  State<InventoryStatusScreen> createState()=>_InventoryStatusScreenState();
}

class _InventoryStatusScreenState extends State<InventoryStatusScreen>{
  final db=WmsDatabase.instance;
  List<Map<String,Object?>> rows=[];
  bool loading=true;
  String filter='all';
  bool get ar=>widget.language=='ar';
  String tr(String a,String e,String f)=>ar?a:(widget.language=='fr'?f:e);
  @override void initState(){super.initState();refresh();}
  Future<void> refresh()async{
    setState(()=>loading=true);
    final result=await db.inventoryConditionSummary();
    if(!mounted)return;
    setState(() { rows=result; loading=false; });
  }
  String status(Map<String,Object?> p){
    final qty=(p['stock_base'] as num?)?.toDouble()??0;
    final min=(p['min_stock_base'] as num?)?.toDouble()??0;
    final damaged=(p['damaged_flagged_base'] as num?)?.toDouble()??0;
    final expiry=DateTime.tryParse(p['nearest_expiry_date']?.toString()??'');
    final now=DateTime.now();
    if(expiry!=null && !expiry.isAfter(DateTime(now.year,now.month,now.day)))return 'expired';
    if(expiry!=null && expiry.difference(DateTime(now.year,now.month,now.day)).inDays<=30)return 'near';
    if(qty<=0)return 'empty';
    if(damaged>0)return 'damaged';
    if(min>0 && qty<=min)return 'low';
    final last=DateTime.tryParse(p['last_activity_at']?.toString()??'');
    if(last!=null && now.difference(last).inDays>=30)return 'stagnant';
    return 'good';
  }
  String label(String s)=>switch(s){
    'expired'=>tr('منتهي الصلاحية','Expired','Expiré'),
    'near'=>tr('قريب الانتهاء','Near expiry','Bientôt périmé'),
    'empty'=>tr('نافد','Out of stock','Épuisé'),
    'low'=>tr('قريب من النفاد','Low stock','Stock faible'),
    'damaged'=>tr('به كمية تالفة مسجلة','Damaged quantity flagged','Quantité endommagée signalée'),
    'stagnant'=>tr('راكد (30 يوماً بلا حركة)','Stagnant (30 days without movement)','Dormant (30 jours sans mouvement)'),
    _=>tr('طبيعي','Normal','Normal'),
  };
  Future<void> flagDamaged(Map<String,Object?> p)async{
    final qty=TextEditingController();
    final reason=TextEditingController();
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:Text(tr('تسجيل كمية تالفة','Flag damaged quantity','Signaler une quantité endommagée')),
      content:Column(mainAxisSize:MainAxisSize.min,children:[
        Text('${p['name']} · ${p['base_unit_name']}'),
        TextField(controller:qty,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr('الكمية التالفة','Damaged quantity','Quantité endommagée'))),
        TextField(controller:reason,decoration:InputDecoration(labelText:tr('سبب التلف','Reason','Motif'))),
      ]),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('تسجيل','Record','Enregistrer')))],
    ));
    if(ok==true){
      try{
        await db.flagInventoryCondition(productId:p['id'] as int,conditionType:'damaged',quantityBase:double.parse(qty.text),reason:reason.text,createdBy:(widget.user['id'] as num?)?.toInt()??1);
        await refresh();
      }catch(e){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(e.toString())));}
    }
    qty.dispose();reason.dispose();
  }
  Future<void> writeOffDamaged(Map<String,Object?> p)async{
    final qty=TextEditingController();
    final reason=TextEditingController();
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:Text(tr('اعتماد إتلاف كمية تالفة','Approve damaged stock write-off','Approuver la sortie du stock endommagé')),
      content:Column(mainAxisSize:MainAxisSize.min,children:[
        Text('${p['name']} · ${p['base_unit_name']}'),
        Text('${tr('التالف المسجل','Flagged damaged','Endommagé signalé')}: ${p['damaged_flagged_base']}'),
        TextField(controller:qty,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr('الكمية المراد استبعادها','Quantity to write off','Quantité à sortir'))),
        TextField(controller:reason,decoration:InputDecoration(labelText:tr('سبب الإتلاف','Write-off reason','Motif de sortie'))),
      ]),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('اعتماد الإتلاف','Approve write-off','Approuver')))],
    ));
    if(ok==true){
      try{
        await db.writeOffDamagedInventory(
          productId:p['id'] as int,
          quantityBase:double.parse(qty.text),
          approvedBy:(widget.user['id'] as num?)?.toInt()??1,
          reason:reason.text,
        );
        await refresh();
        if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(tr('تم استبعاد التالف من المخزون','Damaged stock written off','Stock endommagé sorti du stock'))));
      }catch(e){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(e.toString())));}
    }
    qty.dispose();reason.dispose();
  }

  @override Widget build(BuildContext context)=>Directionality(
    textDirection:ar?TextDirection.rtl:TextDirection.ltr,
    child:Scaffold(
      appBar:AppBar(title:Text(tr('جرد وحالة المخزون','Inventory status & stocktake','État et inventaire du stock'))),
      body:loading?const Center(child:CircularProgressIndicator()):RefreshIndicator(
        onRefresh:refresh,
        child:ListView(padding:const EdgeInsets.all(12),children:[
          Wrap(spacing:8,runSpacing:8,children:[
            for(final item in <String>['all','low','empty','near','expired','stagnant','damaged'])
              ChoiceChip(label:Text(item=='all'?tr('الكل','All','Tout'):label(item)),selected:filter==item,onSelected:(_)=>setState(()=>filter=item)),
          ]),
          const SizedBox(height:8),
          ...rows.where((p)=>filter=='all'||status(p)==filter).map((p){
            final state=status(p);
            final qty=(p['stock_base'] as num?)?.toDouble()??0;
            final damaged=(p['damaged_flagged_base'] as num?)?.toDouble()??0;
            final available=qty-damaged;
            return Card(child:ListTile(
              title:Text('${p['name']}'),
              subtitle:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
                Text('${tr('الرصيد الفعلي','Physical balance','Stock physique')}: $qty ${p['base_unit_name']}'),
                Text('${tr('الصالح للصرف','Available to issue','Disponible à sortir')}: $available ${p['base_unit_name']}'),
                if(damaged>0)Text('${tr('التالف المسجل','Flagged damaged','Endommagé signalé')}: $damaged ${p['base_unit_name']}'),
                if(p['nearest_expiry_date']!=null)Text('${tr('أقرب صلاحية','Nearest expiry','Expiration la plus proche')}: ${p['nearest_expiry_date']}'),
                Text(label(state),style:TextStyle(fontWeight:FontWeight.w600,color:state=='good'?Colors.green:Colors.deepOrange)),
              ]),
              isThreeLine:true,
              trailing:Wrap(spacing:2,children:[
                IconButton(tooltip:tr('تسجيل تالف','Flag damaged','Signaler endommagé'),icon:const Icon(Icons.report_problem_outlined),onPressed:()=>flagDamaged(p)),
                if(damaged>0)IconButton(tooltip:tr('اعتماد استبعاد التالف','Approve write-off','Approuver la sortie'),icon:const Icon(Icons.delete_sweep_outlined),onPressed:()=>writeOffDamaged(p)),
              ]),
            ));
          }),
        ]),
      ),
    ),
  );
}
