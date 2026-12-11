import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';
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
  final connectionCodeController = TextEditingController();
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

  Future<void> _scanConnectionQr() async {
    final scanned = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(tr('امسح QR من الهاتف الرئيسي','Scan the QR from the main phone','Scannez le QR du téléphone principal')),
        content: SizedBox(
          width: 300, height: 320,
          child: MobileScanner(
            onDetect: (capture) {
              for (final barcode in capture.barcodes) {
                final value = barcode.rawValue;
                if (value != null && value.startsWith('NWM1|')) {
                  Navigator.of(dialogContext).pop(value);
                  break;
                }
              }
            },
          ),
        ),
        actions: [TextButton(onPressed:()=>Navigator.of(dialogContext).pop(),child:Text(tr('إلغاء','Cancel','Annuler')))],
      ),
    );
    if (scanned != null && mounted) {
      connectionCodeController.text = scanned;
      await _pairClient();
    }
  }

  Future<void> _pairClient() async {
    setState(() { busy = true; status = ''; });
    try {
      final parts = connectionCodeController.text.trim().split('|');
      if (parts.length != 3 || parts[0] != 'NWM1') {
        throw const FormatException('كود الاتصال غير صحيح. انسخ الكود كاملًا من الهاتف الرئيسي.');
      }
      await service.registerWithHost(
        host: parts[1], pairingCode: parts[2],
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
    connectionCodeController.dispose(); labelController.dispose();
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
            Text(tr('امسح صورة QR من الهاتفين الآخرين للاتصال','Scan this QR image from the other two phones to connect','Scannez cette image QR depuis les deux autres téléphones pour vous connecter')),
            ...addresses.map((ip) {
              final connectionCode = 'NWM1|http://' + ip + ':8787|' + pairingCode!;
              return Center(child:Padding(
                padding:const EdgeInsets.symmetric(vertical:12),
                child:Column(children:[
                  QrImageView(data:connectionCode,size:230,backgroundColor:Colors.white),
                  const SizedBox(height:8),
                  SelectableText(ip + ':8787',textAlign:TextAlign.center),
                  IconButton(tooltip:tr('نسخ كود الاتصال','Copy connection code','Copier le code'),onPressed:()=>Clipboard.setData(ClipboardData(text:connectionCode)),icon:const Icon(Icons.copy)),
                ]),
              ));
            }),
            Text(tr(
              'على كل هاتف تابع: الصق كود الاتصال كاملًا في الخانة أدناه. يجب أن تكون الهواتف على الشبكة المحلية نفسها أثناء الربط.',
              'On each client phone, paste the complete connection code below. Phones must be on the same local network while pairing.',
              'Sur chaque téléphone client, collez le code complet ci-dessous. Les téléphones doivent être sur le même réseau local pendant l’association.',
            )),
            OutlinedButton(onPressed:busy?null:_stopHost,child:Text(tr('إيقاف الخادم','Stop host','Arrêter le serveur'))),
          ],
        ],
      ))),
      Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(tr('تسجيل هاتف تابع','Register a client phone','Enregistrer un téléphone client'),style:Theme.of(context).textTheme.titleMedium),
          const SizedBox(height:8),
          OutlinedButton.icon(
            onPressed:busy?_scanConnectionQr:null,
            icon:const Icon(Icons.qr_code_scanner),
            label:Text(tr('مسح QR للاتصال','Scan QR to connect','Scanner le QR pour se connecter')),
          ),
          TextField(controller:connectionCodeController,maxLines:3,decoration:InputDecoration(labelText:tr('أو الصق كود الاتصال يدويًا','Or paste the connection code manually','Ou collez le code de connexion manuellement'))),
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
