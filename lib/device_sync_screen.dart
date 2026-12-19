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
  List<Map<String,Object?>> receivedBackups = [];
  String status = '';
  String deviceRole = 'cashier';
  String hostConnectionMode = 'hotspot';
  String clientConnectionMode = 'hotspot';
  String? selectedAddress;
  String? hostFingerprint;
  final certificateController = TextEditingController();
  final privateKeyController = TextEditingController();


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
      final backups = await service.receivedBackups();
      if (mounted) setState(() { devices = rows; receivedBackups = backups; });
    } catch (_) {}
  }

  Future<void> _startHost() async {
    setState(() { busy = true; status = ''; });
    try {
      final code = await service.startHost();
      final fingerprint = await service.tlsFingerprint();
      final ips = await service.localIpv4Addresses();
      if (!mounted) return;
      setState(() {
        pairingCode = code;
        hostFingerprint = fingerprint;
        addresses = ips;
        selectedAddress = ips.isNotEmpty ? ips.first : null;
        status = tr('الخادم يعمل. تأكد من اتصال الهاتفين بالطريقة المختارة.','Host is running. Ensure both phones use the selected connection method.','Le serveur fonctionne. Vérifiez que les deux téléphones utilisent la méthode choisie.');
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
                if (value != null && value.startsWith('NWM3|')) {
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
      String host;
      String pairingCode;
      String fingerprint;
      if (parts.length == 5 && parts[0] == 'NWM3') {
        host = parts[2];
        pairingCode = parts[3];
        fingerprint = parts[4];
      } else {
        throw const FormatException('كود الاتصال غير صحيح. امسح رمز QR أو الصق الكود كاملًا من الهاتف الرئيسي.');
      }
      await service.registerWithHost(
        host: host, pairingCode: pairingCode,
        deviceLabel: labelController.text, deviceRole: deviceRole,
        hostFingerprint: fingerprint,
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
      var backupMessage = '';
      if (result['status'] == 'approved') {
        try {
          final sent = await service.uploadLatestBackup();
          backupMessage = sent
              ? tr(' • تم إرسال أحدث نسخة احتياطية إلى الهاتف الرئيسي',' • Latest backup sent to the main phone',' • La dernière sauvegarde a été envoyée au téléphone principal')
              : '';
        } catch (e) {
          backupMessage = tr(' • تعذر إرسال النسخة الآن: $e',' • Backup upload pending: $e',' • Envoi de sauvegarde en attente : $e');
        }
      }
      if (mounted) setState(() => status =
        result['status'].toString() + ' • ' + result['device_role'].toString() + backupMessage);
    } catch (e) {
      if (mounted) setState(() => status = e.toString());
    } finally { if (mounted) setState(() => busy = false); }
  }


  Future<void> _sendBackupNow() async {
    setState(() { busy = true; status = ''; });
    try {
      final sent = await service.uploadLatestBackup();
      if (mounted) {
        setState(() => status = sent
            ? tr('تم إرسال أحدث نسخة احتياطية والتحقق منها على الهاتف الرئيسي.','Latest backup was uploaded and verified on the main phone.','La dernière sauvegarde a été envoyée et vérifiée sur le téléphone principal.')
            : tr('لا توجد نسخة جديدة للإرسال أو الهاتف الرئيسي غير متاح.','No new backup to send, or the main phone is unavailable.','Aucune nouvelle sauvegarde à envoyer ou téléphone principal indisponible.'));
      }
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
    connectionCodeController.dispose(); labelController.dispose();
    certificateController.dispose(); privateKeyController.dispose();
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
            'اختر نوع الاتصال أولاً. يجب إعداد شهادة TLS قبل تشغيل الخادم. أبقِ الهاتفين على الشبكة المناسبة أثناء الربط.',
            'Choose the connection type first. A TLS certificate must be configured before starting the host.',
            'Choisissez d’abord le type de connexion. Un certificat TLS doit être configuré avant le démarrage.',
          )),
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
          ExpansionTile(
            title: Text(tr('إعداد شهادة الاتصال الآمن TLS','Configure secure TLS certificate','Configurer le certificat TLS sécurisé')),
            children: [
              TextField(controller: certificateController, minLines: 3, maxLines: 5,
                decoration: InputDecoration(labelText: tr('شهادة الخادم PEM','Server certificate PEM','Certificat serveur PEM'))),
              TextField(controller: privateKeyController, minLines: 3, maxLines: 5, obscureText: true,
                decoration: InputDecoration(labelText: tr('المفتاح الخاص PEM (سري)','Private key PEM (secret)','Clé privée PEM (secrète)'))),
              Align(alignment: Alignment.centerRight, child: FilledButton(
                onPressed: busy ? null : () async {
                  try {
                    await service.configureTlsIdentity(
                      certificatePem: certificateController.text.trim(),
                      privateKeyPem: privateKeyController.text.trim(),
                    );
                    if (mounted) setState(() => status = tr('تم حفظ هوية TLS في التخزين الآمن.','TLS identity stored securely.','Identité TLS enregistrée de manière sécurisée.'));
                  } catch (e) { if (mounted) setState(() => status = e.toString()); }
                },
                child: Text(tr('حفظ شهادة TLS','Save TLS identity','Enregistrer l’identité TLS')),
              )),
            ],
          ),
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
                final connectionCode = 'NWM3|' + hostConnectionMode + '|https://' + selectedAddress! + ':8787|' + pairingCode! + '|' + hostFingerprint!;
                return Center(child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Column(children: [
                    Text(modeLabel(hostConnectionMode), style: Theme.of(context).textTheme.titleMedium),
                    QrImageView(data: connectionCode, size: 230, backgroundColor: Colors.white),
                    const SizedBox(height: 8),
                    SelectableText(selectedAddress! + ':8787\\nSHA-256: ' + hostFingerprint!, textAlign: TextAlign.center),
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
          DropdownButtonFormField<String>(
            value: clientConnectionMode,
            decoration: InputDecoration(labelText: tr('اختر طريقة الاتصال','Choose connection method','Choisir le type de connexion')),
            items: [
              for (final mode in ['hotspot','wifi','lan','sim'])
                DropdownMenuItem(value: mode, child: Text(modeLabel(mode))),
            ],
            onChanged: (v) => setState(() => clientConnectionMode = v ?? 'hotspot'),
          ),
          if (clientConnectionMode == 'sim')
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(tr(
                'اتصال SIM يحتاج خادمًا وسيطًا آمنًا. لم يتم تفعيله بعد.',
                'SIM connection needs a secure relay server and is not enabled yet.',
                'La connexion SIM nécessite un relais sécurisé et n’est pas encore activée.',
              ), style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          OutlinedButton.icon(
            onPressed:busy || clientConnectionMode == 'sim' ? null : _scanConnectionQr,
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
          OutlinedButton.icon(onPressed:busy?null:_sendBackupNow,icon:const Icon(Icons.cloud_upload_outlined),label:Text(tr('إرسال النسخة الاحتياطية الآن','Send backup now','Envoyer la sauvegarde maintenant'))),
        ],
      ))),
      Card(child:Padding(padding:const EdgeInsets.all(14),child:Column(
        crossAxisAlignment:CrossAxisAlignment.stretch,children:[
          Text(tr('النسخ الاحتياطية المستلمة على الهاتف الرئيسي','Backups received on the main phone','Sauvegardes reçues sur le téléphone principal'),style:Theme.of(context).textTheme.titleMedium),
          const SizedBox(height:8),
          Text(tr('كل جهاز تابع يحتفظ بأرشيف مستقل. هذه النسخ لا تُدمج في قاعدة بيانات الهاتف الرئيسي ولا تستبدلها.','Each client device has a separate archive. These backups are not merged into or substituted for the main phone database.','Chaque appareil client conserve une archive séparée. Ces sauvegardes ne sont pas fusionnées avec la base du téléphone principal.')),
          const SizedBox(height:8),
          if(receivedBackups.isEmpty) Text(tr('لم تصل نسخ احتياطية من الأجهزة التابعة بعد.','No client backups have been received yet.','Aucune sauvegarde des appareils clients reçue pour le moment.')),
          ...receivedBackups.map((b)=>ListTile(
            leading:const Icon(Icons.verified_outlined),
            title:Text((b['device_label'] ?? b['device_id'] ?? '').toString()),
            subtitle:Text(
              (b['filename'] ?? '').toString() + '\n' +
              tr('وصلت: ','Received: ','Reçue : ') + (b['received_at'] ?? '').toString() +
              ' • ' + (((b['size_bytes'] as num?)?.toDouble() ?? 0) / (1024*1024)).toStringAsFixed(1) + ' MB',
            ),
            isThreeLine:true,
          )),
          OutlinedButton.icon(onPressed:_loadDevices,icon:const Icon(Icons.refresh),label:Text(tr('تحديث النسخ المستلمة','Refresh received backups','Actualiser les sauvegardes reçues'))),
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
