import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'data/device_sync_service.dart';

class DeviceSyncScreen extends StatefulWidget {
  const DeviceSyncScreen({
    super.key, required this.language, required this.userId,
  });
  final String language;
  final int userId;
  @override
  State<DeviceSyncScreen> createState() => _DeviceSyncScreenState();
}

class _DeviceSyncScreenState extends State<DeviceSyncScreen> {
  final service = DeviceSyncService.instance;
  final hostController = TextEditingController(text: 'http://192.168.43.1:8787');
  final codeController = TextEditingController();
  final labelController = TextEditingController();
  bool busy = false;
  String? pairingCode;
  List<String> addresses = [];
  List<Map<String,Object?>> devices = [];
  String status = '';
  String deviceRole = 'cashier';

  bool get ar => widget.language == 'ar';
  String tr(String a,String e,String f)=>ar?a:(widget.language=='fr'?f:e);

  @override
  void initState() {
    super.initState();
    labelController.text = tr('هاتف الكاشير','Cashier phone','Téléphone caisse');
    _loadDevices();
  }

  Future<void> _loadDevices() async {
    try {
      final rows = await service.registeredDevices();
      if (mounted) setState(() => devices = rows);
    } catch (_) {}
  }

  Future<void> _startHost() async {
    setState(() { busy = true; status = ''; });
    try {
      final code = await service.startHost();
      final ips = await service.localIpv4Addresses();
      if (!mounted) return;
      setState(() {
        pairingCode = code;
        addresses = ips;
        status = tr('الخادم يعمل. فعّل نقطة الاتصال أولاً.','Host is running. Enable Android hotspot first.','Le serveur fonctionne. Activez d’abord le point d’accès.');
      });
    } catch (e) {
      if (mounted) setState(() => status = e.toString());
    } finally { if (mounted) setState(() => busy = false); }
  }

  Future<void> _stopHost() async {
    await service.stopHost();
    if (mounted) setState(() { pairingCode = null; addresses = []; });
  }

  Future<void> _pairClient() async {
    setState(() { busy = true; status = ''; });
    try {
      await service.registerWithHost(
        host: hostController.text, pairingCode: codeController.text,
        deviceLabel: labelController.text, deviceRole: deviceRole,
      );
      if (mounted) setState(() => status = tr(
        'تم تسجيل الهاتف. ينتظر موافقة المدير من الهاتف الرئيسي.',
        'Phone registered. Waiting for administrator approval on the main phone.',
        'Téléphone enregistré. En attente de l’approbation sur le téléphone principal.',
      ));
    } catch (e) {
      if (mounted) setState(() => status = e.toString());
    } finally { if (mounted) setState(() => busy = false); }
  }

  Future<void> _checkStatus() async {
    setState(() { busy = true; status = ''; });
    try {
      final result = await service.checkClientStatus();
      if (mounted) setState(() => status =
        result['status'].toString() + ' • ' + result['device_role'].toString());
    } catch (e) {
      if (mounted) setState(() => status = e.toString());
    } finally { if (mounted) setState(() => busy = false); }
  }

  Future<void> _setDevice(Map<String,Object?> device,String next,{String? role}) async {
    try {
      await service.setDeviceStatus(
        id: device['id'] as int, status: next, adminId: widget.userId,
        deviceRole: role,
      );
      await _loadDevices();
    } catch (e) {
      if (mounted) setState(() => status = e.toString());
    }
  }

  @override
  void dispose() {
    hostController.dispose(); codeController.dispose(); labelController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr('ربط الأجهزة','Device connection','Connexion des appareils'))),
    body: ListView(padding: const EdgeInsets.all(16), children: [
      Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(tr('الهاتف الرئيسي – المدير','Main phone – Administrator','Téléphone principal – Administrateur'),style:Theme.of(context).textTheme.titleMedium),
          const SizedBox(height:8),
          Text(tr(
            'فعّل نقطة اتصال الهاتف من إعدادات Android، ثم شغّل خادم NaeemSoft هنا. أبقِ الشاشة مفتوحة أثناء الربط.',
            'Enable Android hotspot in system settings, then start the NaeemSoft host here. Keep this screen open while pairing.',
            'Activez le point d’accès Android, puis démarrez le serveur NaeemSoft ici. Gardez cet écran ouvert pendant l’association.',
          )),
          const SizedBox(height:10),
          FilledButton.icon(
            onPressed:busy||service.isHosting?null:_startHost,
            icon:const Icon(Icons.wifi_tethering),
            label:Text(tr('تشغيل الخادم وإظهار رمز الربط','Start host and show pairing code','Démarrer et afficher le code')),
          ),
          if(pairingCode!=null)...[
            Text(tr('رمز ربط مؤقت لمرة واحدة','Temporary one-time pairing code','Code temporaire à usage unique')),
            Center(child:Text(pairingCode!,style:Theme.of(context).textTheme.headlineLarge)),
            ...addresses.map((ip)=>Row(children:[
              Expanded(child:SelectableText('http://' + ip + ':8787')),
              IconButton(onPressed:()=>Clipboard.setData(ClipboardData(text:'http://' + ip + ':8787')),icon:const Icon(Icons.copy)),
            ])),
            Text(tr(
              'أدخل عنوان IP والرمز في الهاتفين الآخرين. لا تشارك الرمز خارج المؤسسة.',
              'Enter the IP address and code on the other two phones. Do not share the code outside the organization.',
              'Saisissez l’adresse IP et le code sur les deux autres téléphones. Ne partagez pas le code hors de l’organisation.',
            )),
            OutlinedButton(onPressed:busy?null:_stopHost,child:Text(tr('إيقاف الخادم','Stop host','Arrêter le serveur'))),
          ],
        ],
      ))),
      Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(tr('تسجيل هاتف تابع','Register a client phone','Enregistrer un téléphone client'),style:Theme.of(context).textTheme.titleMedium),
          const SizedBox(height:8),
          TextField(controller:hostController,decoration:InputDecoration(labelText:tr('عنوان الهاتف الرئيسي','Main phone address','Adresse du téléphone principal'))),
          TextField(controller:codeController,keyboardType:TextInputType.number,maxLength:6,decoration:InputDecoration(labelText:tr('رمز الربط','Pairing code','Code d’association'))),
          TextField(controller:labelController,decoration:InputDecoration(labelText:tr('اسم الهاتف','Phone label','Nom du téléphone'))),
          DropdownButtonFormField<String>(
            value:deviceRole,
            decoration:InputDecoration(labelText:tr('وظيفة الهاتف','Phone role','Rôle du téléphone')),
            items:[
              DropdownMenuItem(value:'cashier',child:Text(tr('الكاشير / المبيعات','Cashier / Sales','Caisse / Ventes'))),
              DropdownMenuItem(value:'inventory',child:Text(tr('المخزون / الاستلام والجرد','Inventory / Receiving & stocktake','Stock / Réception et inventaire'))),
            ],
            onChanged:(v)=>setState(()=>deviceRole=v??'cashier'),
          ),
          FilledButton(onPressed:busy?null:_pairClient,child:Text(tr('طلب الربط','Request pairing','Demander la connexion'))),
          OutlinedButton(onPressed:busy?null:_checkStatus,child:Text(tr('فحص حالة الموافقة','Check approval status','Vérifier l’approbation'))),
        ],
      ))),
      Card(child:Padding(padding:const EdgeInsets.all(14),child:Column(
        crossAxisAlignment:CrossAxisAlignment.stretch,children:[
          Text(tr('الأجهزة المسجلة','Registered devices','Appareils enregistrés'),style:Theme.of(context).textTheme.titleMedium),
          const SizedBox(height:8),
          if(devices.isEmpty) Text(tr('لا توجد أجهزة مسجلة بعد','No devices registered','Aucun appareil enregistré')),
          ...devices.map((d)=>ListTile(
            leading:Icon(d['status']=='approved'?Icons.verified_user:d['status']=='revoked'?Icons.block:Icons.pending),
            title:Text(d['device_label'].toString()),
            subtitle:Text(d['device_role'].toString() + ' • ' + d['status'].toString()),
            trailing:PopupMenuButton<String>(
              onSelected:(v)=>v=='revoked'?_setDevice(d,'revoked'):_setDevice(d,'approved',role:v),
              itemBuilder:(_)=>[
                if(d['status']!='approved') PopupMenuItem(value:'cashier',child:Text(tr('اعتماد كاشير','Approve as cashier','Approuver comme caissier'))),
                if(d['status']!='approved') PopupMenuItem(value:'inventory',child:Text(tr('اعتماد مسؤول مخزون','Approve as inventory','Approuver comme magasinier'))),
                if(d['status']!='revoked') PopupMenuItem(value:'revoked',child:Text(tr('إلغاء الوصول','Revoke access','Révoquer l’accès'))),
              ],
            ),
          )),
          OutlinedButton.icon(onPressed:_loadDevices,icon:const Icon(Icons.refresh),label:Text(tr('تحديث القائمة','Refresh list','Actualiser'))),
        ],
      ))),
      if(status.isNotEmpty) Padding(padding:const EdgeInsets.all(8),child:SelectableText(status)),
      const SizedBox(height:24),
      Text(tr(
        'تنبيه: هذه المرحلة تنفّذ الاتصال والتسجيل والموافقة وإلغاء الوصول. مزامنة الفواتير وحركات المخزون الفعلية لم تُفعّل بعد؛ لا تستخدم الهواتف التابعة لتسجيل عمليات حقيقية حتى اكتمال محرك مزامنة المعاملات واختباره.',
        'Important: this phase implements connectivity, registration, approval and revocation. Actual invoice and stock-movement synchronization is not enabled yet. Do not use client phones for live transactions until the transaction sync engine is implemented and tested.',
        'Important : cette étape met en place la connexion, l’enregistrement, l’approbation et la révocation. La synchronisation réelle des factures et du stock n’est pas encore activée.',
      ),style:Theme.of(context).textTheme.bodySmall),
    ]),
  );
}
