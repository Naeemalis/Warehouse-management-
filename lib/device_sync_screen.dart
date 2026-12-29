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
  final labelController = TextEditingController();
  bool busy = false;
  String? pairingCode;
  List<String> addresses = [];
  List<Map<String,Object?>> devices = [];
  String status = '';
  String deviceRole = 'cashier';
  String hostConnectionMode = 'hotspot';
  String? selectedAddress;


  String modeLabel(String mode) => switch (mode) {
    'hotspot' => tr('نقطة اتصال الهاتف','Phone hotspot','Point d’accès du téléphone'),
    'wifi' => 'Wi-Fi',
    'lan' => tr('الشبكة المحلية LAN','Local network LAN','Réseau local LAN'),
    'sim' => tr('بيانات SIM / الإنترنت','SIM mobile data / Internet','Données SIM / Internet'),
    _ => mode,
  };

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
      if (mounted) setState(() { devices = rows; });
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
        selectedAddress = ips.isNotEmpty ? ips.first : null;
        status = tr('الخادم يعمل. تأكد من اتصال الهاتفين بالطريقة المختارة.','Host is running. Ensure both phones use the selected connection method.','Le serveur fonctionne. Vérifiez que les deux téléphones utilisent la méthode choisie.');
      });
    } catch (_) {
      if (mounted) setState(() => status = tr(
        'تعذر تشغيل الخادم: النقل الآمن TLS لم يكتمل بعد. لم يتم إنشاء QR أو فتح منفذ HTTP.',
        'Host startup blocked: verified TLS transport is not implemented. No QR was created and no HTTP listener was opened.',
        'Démarrage bloqué : le transport TLS vérifié n’est pas implémenté. Aucun QR n’a été créé et aucun serveur HTTP n’a été ouvert.',
      ));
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
                if (value != null && value.startsWith('NWM4|')) {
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
      await _pairClient(scanned);
    }
  }

  Future<void> _pairClient(String scannedCode) async {
    setState(() { busy = true; status = ''; });
    try {
      final parts = scannedCode.trim().split('|');
      String host;
      String pairingCode;
      if (parts.length == 4 && parts[0] == 'NWM4') {
        host = parts[2];
        pairingCode = parts[3];
      } else {
        throw const FormatException('كود الاتصال غير صحيح. امسح رمز QR أو الصق الكود كاملًا من الهاتف الرئيسي.');
      }
      await service.registerWithHost(
        host: host, pairingCode: pairingCode,
        deviceLabel: labelController.text, deviceRole: deviceRole,
      );
      if (mounted) setState(() => status = tr(
        'تم تسجيل الهاتف. ينتظر موافقة المدير من الهاتف الرئيسي.',
        'Phone registered. Waiting for administrator approval on the main phone.',
        'Téléphone enregistré. En attente de l’approbation sur le téléphone principal.',
      ));
    } catch (_) {
      if (mounted) setState(() => status = tr(
        'تعذر ربط الهاتف: التسجيل الآمن عبر TLS غير متاح بعد. لم تُرسل بيانات الربط.',
        'Client enrollment is blocked until verified TLS is available. No pairing data was transmitted.',
        'L’association est bloquée jusqu’à la disponibilité de TLS vérifié. Aucune donnée de connexion n’a été transmise.',
      ));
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

  Future<void> _syncAllDataNow() async {
    setState(() { busy = true; status = ''; });
    try {
      final result = await service.checkClientStatus();
      if (result['status'] != 'approved') {
        throw StateError(tr(
          'يجب اعتماد الهاتف أولاً من الهاتف الرئيسي.',
          'This phone must first be approved by the main phone.',
          'Ce téléphone doit d’abord être approuvé par le téléphone principal.',
        ));
      }
      final count = await service.syncReplicaFromHost();
      if (mounted) setState(() => status = tr(
        'اكتملت مزامنة $count تغييراً من قاعدة بيانات الهاتف الرئيسي.',
        '$count changes synchronized from the main phone database.',
        '$count modifications synchronisées depuis la base du téléphone principal.',
      ));
    } catch (e) {
      if (mounted) setState(() => status = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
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
    labelController.dispose();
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
          Text(
            tr(
              'اختيار الشبكة وحده لا يكفي لحماية الربط. يجب أولاً إعداد TLS والتحقق من شهادة الجهاز المضيف. الربط وإظهار QR متوقفان حالياً حتى تكتمل هذه الحماية؛ لن تُرسل كلمات مرور أو رموز اعتماد عبر HTTP.',
              'Choosing a network is not enough to secure pairing. TLS and host-certificate verification must be implemented first. Pairing and QR generation are currently disabled until then; passwords and credentials will not be sent over HTTP.',
              'Le choix du réseau ne suffit pas à sécuriser l’association. TLS et la vérification du certificat de l’hôte doivent d’abord être implémentés. L’association et le QR sont actuellement désactivés ; aucun mot de passe ni identifiant ne sera envoyé via HTTP.',
            ),
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
          const SizedBox(height:10),
          DropdownButtonFormField<String>(
            value: hostConnectionMode,
            decoration: InputDecoration(labelText: tr('طريقة اتصال الهاتف الرئيسي','Main phone connection method','Méthode de connexion du téléphone principal')),
            items: [
              for (final mode in ['hotspot','wifi','lan','sim'])
                DropdownMenuItem(value: mode, child: Text(modeLabel(mode))),
            ],
            onChanged: (v) => setState(() => hostConnectionMode = v ?? 'hotspot'),
          ),
          if (hostConnectionMode == 'sim')
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                tr('الاتصال عبر بيانات SIM يتطلب خادم وسيطًا آمنًا على الإنترنت. هذه البنية غير مهيأة في المشروع حاليًا؛ لذلك لن نعرض QR غير قابل للعمل.',
                   'SIM Internet connectivity requires a secure relay server. That infrastructure is not configured yet, so no non-working QR will be shown.',
                   'La connexion Internet SIM nécessite un relais sécurisé. Cette infrastructure n’est pas encore configurée; aucun QR non fonctionnel ne sera affiché.'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          if (hostConnectionMode != 'sim' && addresses.isNotEmpty)
            DropdownButtonFormField<String>(
              value: selectedAddress,
              decoration: InputDecoration(labelText: tr('عنوان الشبكة لهذا الاتصال','Network address for this connection','Adresse réseau pour cette connexion')),
              items: addresses.map((ip) => DropdownMenuItem(value: ip, child: Text(ip))).toList(),
              onChanged: (v) => setState(() => selectedAddress = v),
            ),
          const SizedBox(height:10),
          const SizedBox(height:10),
          FilledButton.icon(
            onPressed:busy||service.isHosting?null:_startHost,
            icon:const Icon(Icons.wifi_tethering),
            label:Text(tr('تشغيل الخادم وإظهار رمز الربط','Start host and show pairing code','Démarrer et afficher le code')),
          ),
          if(pairingCode!=null)...[
            Text(tr('امسح صورة QR من الهاتفين الآخرين للاتصال','Scan this QR image from the other two phones to connect','Scannez cette image QR depuis les deux autres téléphones pour vous connecter')),
            if (hostConnectionMode != 'sim' && selectedAddress != null) ...[
              Builder(builder: (context) {
                final connectionCode = 'NWM4|' + hostConnectionMode + '|http://' + selectedAddress! + ':8787|' + pairingCode!;
                return Center(child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Column(children: [
                    Text(modeLabel(hostConnectionMode), style: Theme.of(context).textTheme.titleMedium),
                    QrImageView(data: connectionCode, size: 230, backgroundColor: Colors.white),
                    const SizedBox(height: 8),
                    SelectableText('http://' + selectedAddress! + ':8787', textAlign: TextAlign.center),
                    IconButton(
                      tooltip: tr('نسخ كود الاتصال','Copy connection code','Copier le code'),
                      onPressed: () => Clipboard.setData(ClipboardData(text: connectionCode)),
                      icon: const Icon(Icons.copy),
                    ),
                  ]),
                ));
              }),
            ],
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
          Text(tr('امسح رمز QR الصادر من الهاتف الرئيسي؛ لا يوجد إدخال يدوي لكود الاتصال.','Scan the QR generated by the main phone; manual connection-code entry is disabled.','Scannez le QR généré par le téléphone principal ; la saisie manuelle du code est désactivée.')),
          OutlinedButton.icon(
            onPressed:busy ? null : _scanConnectionQr,
            icon:const Icon(Icons.qr_code_scanner),
            label:Text(tr('مسح QR للاتصال','Scan QR to connect','Scanner le QR pour se connecter')),
          ),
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
          OutlinedButton(onPressed:busy?null:_checkStatus,child:Text(tr('فحص حالة الموافقة','Check approval status','Vérifier l’approbation'))),
          OutlinedButton.icon(
            onPressed: busy ? null : _syncAllDataNow,
            icon: const Icon(Icons.sync_alt),
            label: Text(tr(
              'مزامنة بيانات المستودع من الهاتف الرئيسي',
              'Sync warehouse data from the main phone',
              'Synchroniser les données depuis le téléphone principal',
            )),
          ),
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
        'تنبيه: هذه المزامنة تنقل بيانات قاعدة الهاتف الرئيسي إلى الهواتف التابعة. الهاتف الرئيسي هو مصدر البيانات المعتمد؛ لم تكتمل بعد مزامنة إرسال العمليات التجارية من الهواتف التابعة إلى الرئيسي.',
        'Important: this synchronization replicates data from the main phone to client phones. The main phone remains authoritative; sending commercial transactions from client phones back to the host is not yet implemented.',
        'Important : cette synchronisation réplique les données du téléphone principal vers les téléphones clients. Le téléphone principal reste la source de référence ; le renvoi des opérations commerciales des clients vers l’hôte n’est pas encore implémenté.',
      ),style:Theme.of(context).textTheme.bodySmall),
    ]),
  );
}
