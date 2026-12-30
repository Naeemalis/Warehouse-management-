import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'data/daily_backup_service.dart';
import 'data/device_sync_service.dart';
import 'data/wms_database.dart';
import 'remote_product_catalog_screen.dart';
import 'remote_inventory_status_screen.dart';
import 'remote_documents_screen.dart';
import 'remote_parties_screen.dart';

/// Keeps a fresh installation from creating a local business database before
/// the user explicitly chooses to host a new warehouse.
class InstallationModeGate extends StatefulWidget {
  const InstallationModeGate({
    super.key,
    required this.hasExistingDatabase,
    required this.isPairedClient,
    required this.language,
    required this.onLanguage,
    required this.child,
  });

  final bool hasExistingDatabase;
  final bool isPairedClient;
  final String language;
  final ValueChanged<String> onLanguage;
  final Widget child;

  @override
  State<InstallationModeGate> createState() => _InstallationModeGateState();
}

class _InstallationModeGateState extends State<InstallationModeGate> {
  bool _startingHost = false;
  bool _hostSelected = false;
  bool _clientSelected = false;
  bool _pairedClient = false;
  String _deviceRole = 'cashier';
  String? _clientStatus;
  bool _clientIsApproved = false;
  bool _employeeBusy = false;
  Map<String,Object?>? _hostEmployee;
  Map<String,Object?>? _runtimeBootstrap;
  final TextEditingController _deviceLabel = TextEditingController();
  final TextEditingController _employeeUsername = TextEditingController();
  final TextEditingController _employeePassword = TextEditingController();
  String? _error;

  @override
  void initState() {
    super.initState();
    _clientSelected = widget.isPairedClient;
    _pairedClient = widget.isPairedClient;
    _deviceLabel.text = widget.language == 'ar' ? 'هاتف تابع' : 'Client device';
    if (_pairedClient) {
      _clientStatus = tr(
        'جارٍ الاتصال بالمضيف قبل تسجيل الدخول...',
        'Connecting to the host before sign-in...',
        'Connexion à l’hôte avant la connexion...',
      );
      Future<void>.microtask(_checkPairedClientStatus);
    }
  }

  String tr(String ar, String en, String fr) =>
      widget.language == 'ar' ? ar : (widget.language == 'fr' ? fr : en);

  Future<void> _scanHostQr() async {
    final scanned = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(tr(
          'امسح رمز QR من الجهاز المضيف',
          'Scan the QR code from the host device',
          'Scannez le QR code de l’appareil hôte',
        )),
        content: SizedBox(
          width: 300,
          height: 320,
          child: MobileScanner(
            onDetect: (capture) {
              for (final barcode in capture.barcodes) {
                final value = barcode.rawValue;
                if (value != null && value.startsWith('NWM5|')) {
                  Navigator.of(dialogContext).pop(value);
                  break;
                }
              }
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(tr('إلغاء', 'Cancel', 'Annuler')),
          ),
        ],
      ),
    );
    if (scanned != null && mounted) {
      await _pairClient(scanned);
    }
  }

  Future<void> _pairClient(String scannedCode) async {
    if (_startingHost || _pairedClient) return;
    setState(() {
      _startingHost = true;
      _error = null;
      _clientStatus = null;
    });
    try {
      final parts = scannedCode.trim().split('|');
      if (parts.length != 5 || parts[0] != 'NWM5') {
        throw const FormatException('Invalid or outdated host QR invitation');
      }
      final result = await DeviceSyncService.instance.registerWithHost(
        host: parts[2],
        pairingCode: parts[3],
        deviceLabel: _deviceLabel.text.trim(),
        deviceRole: _deviceRole,
        certificateFingerprint: parts[4],
      );
      if (mounted) {
        setState(() {
          _pairedClient = true;
          _clientSelected = true;
          _clientStatus = result['status']?.toString() ?? 'pending';
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _startingHost = false);
    }
  }

  Future<void> _checkPairedClientStatus() async {
    if (!_pairedClient || _startingHost) return;
    setState(() {
      _startingHost = true;
      _error = null;
    });
    try {
      final result = await DeviceSyncService.instance.checkClientStatus();
      Map<String,Object?>? restoredEmployee;
      Map<String,Object?>? restoredBootstrap;
      final approved = result['status'] == 'approved';
      if (approved) {
        try {
          restoredEmployee =
              await DeviceSyncService.instance.restoreHostEmployeeSession();
          // A restored session must load the same authoritative runtime
          // profile, permissions, settings and counters as a fresh login.
          restoredBootstrap =
              await DeviceSyncService.instance.fetchRemoteRuntimeBootstrap();
        } catch (_) {
          // Missing/expired sessions return to sign-in. If the runtime
          // bootstrap is temporarily unavailable, keep the session restored
          // but do not display fabricated local/default counters.
          if (restoredEmployee == null) {
            restoredBootstrap = null;
          }
        }
      }
      if (mounted) {
        setState(() {
          _clientIsApproved = approved;
          _hostEmployee = restoredEmployee;
          _runtimeBootstrap = restoredBootstrap;
          _clientStatus = [
            result['status']?.toString() ?? 'unknown',
            result['device_role']?.toString() ?? '',
          ].where((part) => part.isNotEmpty).join(' • ');
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _clientStatus = tr(
            'تعذر الوصول إلى المضيف. لن يتم فتح قاعدة بيانات محلية. تحقق من الشبكة ثم أعد المحاولة.',
            'Host is unreachable. No local database will be opened. Check the network and retry.',
            'Hôte inaccessible. Aucune base locale ne sera ouverte. Vérifiez le réseau puis réessayez.',
          );
          _error = error.toString();
        });
      }
    } finally {
      if (mounted) setState(() => _startingHost = false);
    }
  }

  Future<void> _loginEmployee() async {
    if (_employeeBusy || !_clientIsApproved) return;
    setState(() {
      _employeeBusy = true;
      _error = null;
    });
    try {
      final employee =
          await DeviceSyncService.instance.authenticateEmployeeWithHost(
        username: _employeeUsername.text,
        password: _employeePassword.text,
      );
      // Load the authoritative host profile, permissions, settings and
      // counters immediately after authentication. No local WMS database
      // is opened on this paired client.
      final bootstrap =
          await DeviceSyncService.instance.fetchRemoteRuntimeBootstrap();
      if (mounted) {
        setState(() {
          _hostEmployee = employee;
          _runtimeBootstrap = bootstrap;
          _employeePassword.clear();
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _employeeBusy = false);
    }
  }

  Future<void> _logoutEmployee() async {
    if (_employeeBusy) return;
    setState(() {
      _employeeBusy = true;
      _error = null;
    });
    try {
      await DeviceSyncService.instance.logoutEmployeeFromHost();
      if (mounted) setState(() { _hostEmployee = null; _runtimeBootstrap = null; });
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _employeeBusy = false);
    }
  }

  Widget _buildHostRuntimeSummary(BuildContext context) {
    final bootstrap = _runtimeBootstrap ?? const <String,Object?>{};
    final employee = bootstrap['employee'] is Map
        ? Map<String,Object?>.from(bootstrap['employee'] as Map)
        : const <String,Object?>{};
    final counters = bootstrap['counters'] is Map
        ? Map<String,Object?>.from(bootstrap['counters'] as Map)
        : const <String,Object?>{};
    final labels = <String,String>{
      'active_products': tr('المنتجات النشطة', 'Active products', 'Produits actifs'),
      'pending_products': tr('منتجات بانتظار الاعتماد', 'Products pending approval', 'Produits en attente'),
      'pending_documents': tr('مستندات معلقة', 'Pending documents', 'Documents en attente'),
      'active_suppliers': tr('الموردون النشطون', 'Active suppliers', 'Fournisseurs actifs'),
      'active_customers': tr('العملاء النشطون', 'Active customers', 'Clients actifs'),
      'approved_documents': tr('المستندات المعتمدة', 'Approved documents', 'Documents approuvés'),
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              tr('بيانات مباشرة من المضيف', 'Live host runtime', 'Données en direct de l’hôte'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Text(
              '${employee['role_name'] ?? ''} • ${employee['username'] ?? ''}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const Divider(),
            ...labels.entries.map((entry) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  Expanded(child: Text(entry.value)),
                  Text((counters[entry.key] ?? 0).toString()),
                ],
              ),
            )),
          ],
        ),
      ),
    );
  }

  Future<void> _createHost() async {
    if (_startingHost || widget.isPairedClient || _pairedClient) return;
    setState(() {
      _startingHost = true;
      _error = null;
      _clientSelected = false;
    });
    try {
      // This is the first point at which a new installation may create
      // the warehouse database. Existing databases are never replaced here.
      final database = await WmsDatabase.instance.database;
      await database.insert(
        'sync_protocol_state',
        {'state_key': 'replica_mode', 'state_value': 'host'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await DailyBackupService.initialize();
      if (mounted) setState(() => _hostSelected = true);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _startingHost = false);
    }
  }

  @override
  void dispose() {
    _deviceLabel.dispose();
    _employeeUsername.dispose();
    _employeePassword.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if ((widget.hasExistingDatabase && !widget.isPairedClient) || _hostSelected) {
      return widget.child;
    }

    return Directionality(
      textDirection: widget.language == 'ar' ? TextDirection.rtl : TextDirection.ltr,
      child: Scaffold(
        appBar: AppBar(
          title: Text(tr('بدء استخدام NaeemSoft WMS', 'Start NaeemSoft WMS', 'Démarrer NaeemSoft WMS')),
          actions: [
            PopupMenuButton<String>(
              onSelected: widget.onLanguage,
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'ar', child: Text('العربية')),
                PopupMenuItem(value: 'en', child: Text('English')),
                PopupMenuItem(value: 'fr', child: Text('Français')),
              ],
            ),
          ],
        ),
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(22),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(22),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.warehouse_outlined, size: 58),
                      const SizedBox(height: 16),
                      Text(
                        tr('كيف تريد استخدام هذا الجهاز؟', 'How do you want to use this device?', 'Comment voulez-vous utiliser cet appareil ?'),
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 20),
                      FilledButton.icon(
                        onPressed: (_startingHost || _pairedClient) ? null : _createHost,
                        icon: const Icon(Icons.add_business_outlined),
                        label: Text(tr(
                          'إنشاء حساب جديد لأول مرة – قاعدة بيانات مستقلة على هذا الجهاز (مضيف)',
                          'Create a new account for the first time – separate database on this device (host)',
                          'Créer un compte pour la première fois – base de données séparée sur cet appareil (hôte)',
                        )),
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: (_startingHost || _pairedClient) ? null : () => setState(() {
                          _clientSelected = true;
                          _error = null;
                        }),
                        icon: const Icon(Icons.devices_other),
                        label: Text(tr(
                          'الدخول بحساب موجود – الاتصال بقاعدة بيانات المضيف',
                          'Sign in with an existing account – connect to the host database',
                          'Se connecter avec un compte existant – connexion à la base de l’hôte',
                        )),
                      ),
                      if (_clientSelected) ...[
                        const SizedBox(height: 14),
                        Text(
                          tr(
                            'هذا الجهاز تابع: لا تُدخل اسم المنشأة أو الدولة أو العملة، ولا تُنشئ حساب مسؤول أو قاعدة مخزون مستقلة. سيستقبل هذه البيانات من الجهاز المضيف بعد إتمام الربط.',
                            'This is a client device: do not enter an organization name, country, or currency, and do not create an administrator account or a separate stock database. These settings will be received from the host after pairing.',
                            'Cet appareil est un client : ne saisissez ni nom d’organisation, ni pays, ni devise, et ne créez ni compte administrateur ni base de stock séparée. Ces paramètres seront reçus de l’hôte après l’association.',
                          ),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          tr(
                            'يمكن استخدام حساب الموظف نفسه من أكثر من جهاز معتمد؛ لكل جهاز جلسة مستقلة، بينما تبقى هوية المستخدم والصلاحيات والبيانات على المضيف.',
                            'The same employee account can be used on multiple approved devices. Each device has its own session, while employee identity, permissions, and business data remain on the host.',
                            'Le même compte employé peut être utilisé sur plusieurs appareils approuvés. Chaque appareil possède sa propre session, tandis que l’identité, les autorisations et les données restent sur l’hôte.',
                          ),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        const SizedBox(height: 10),
                        if (!_pairedClient) ...[
                          TextField(
                            controller: _deviceLabel,
                            decoration: InputDecoration(
                              labelText: tr('اسم هذا الجهاز','This device name','Nom de cet appareil'),
                            ),
                          ),
                          const SizedBox(height: 8),
                          DropdownButtonFormField<String>(
                            value: _deviceRole,
                            decoration: InputDecoration(
                              labelText: tr('وظيفة الجهاز','Device role','Rôle de l’appareil'),
                            ),
                            items: [
                              DropdownMenuItem(
                                value: 'cashier',
                                child: Text(tr('الكاشير / المبيعات','Cashier / sales','Caisse / ventes')),
                              ),
                              DropdownMenuItem(
                                value: 'inventory',
                                child: Text(tr('المخزون / الاستلام والجرد','Inventory / receiving and stocktake','Stock / réception et inventaire')),
                              ),
                            ],
                            onChanged: _startingHost ? null : (value) {
                              if (value != null) setState(() => _deviceRole = value);
                            },
                          ),
                          const SizedBox(height: 10),
                          FilledButton.icon(
                            onPressed: _startingHost ? null : _scanHostQr,
                            icon: const Icon(Icons.qr_code_scanner),
                            label: Text(tr('مسح QR الآمن للمضيف','Scan secure host QR','Scanner le QR sécurisé de l’hôte')),
                          ),
                          TextButton(
                            onPressed: _startingHost ? null : () => setState(() {
                              _clientSelected = false;
                              _error = null;
                            }),
                            child: Text(tr('العودة إلى الاختيار','Back to selection','Retour au choix')),
                          ),
                        ] else ...[
                          Text(
                            tr(
                              'تم ربط هذا الجهاز عبر HTTPS والتحقق من بصمة شهادة المضيف. لم تُنشأ قاعدة بيانات مستودع محلية. افحص حالة اعتماد الجهاز أدناه.',
                              'This device is paired over HTTPS and the host certificate fingerprint was verified. No local warehouse database was created. Check device approval below.',
                              'Cet appareil est associé via HTTPS et l’empreinte du certificat hôte a été vérifiée. Aucune base métier locale n’a été créée. Vérifiez l’approbation ci-dessous.',
                            ),
                          ),
                          const SizedBox(height: 8),
                          if (_clientStatus != null)
                            SelectableText(
                              tr('حالة الجهاز: ','Device status: ','État de l’appareil : ') + _clientStatus!,
                            ),
                          OutlinedButton.icon(
                            onPressed: _startingHost ? null : _checkPairedClientStatus,
                            icon: const Icon(Icons.refresh),
                            label: Text(tr('فحص حالة الاتصال والاعتماد','Check connection and approval','Vérifier la connexion et l’approbation')),
                          ),
                          if (_clientIsApproved && _hostEmployee == null) ...[
                            const SizedBox(height: 12),
                            TextField(
                              controller: _employeeUsername,
                              textInputAction: TextInputAction.next,
                              autofillHints: const [AutofillHints.username],
                              decoration: InputDecoration(
                                labelText: tr('اسم المستخدم','Username','Nom d’utilisateur'),
                              ),
                            ),
                            const SizedBox(height: 8),
                            TextField(
                              controller: _employeePassword,
                              obscureText: true,
                              textInputAction: TextInputAction.done,
                              autofillHints: const [AutofillHints.password],
                              onSubmitted: (_) => _loginEmployee(),
                              decoration: InputDecoration(
                                labelText: tr('كلمة المرور','Password','Mot de passe'),
                              ),
                            ),
                            const SizedBox(height: 10),
                            FilledButton.icon(
                              onPressed: (_startingHost || _employeeBusy)
                                  ? null : _loginEmployee,
                              icon: const Icon(Icons.login),
                              label: Text(tr(
                                'الدخول بحساب الموظف الموجود على المضيف',
                                'Sign in with an employee account on the host',
                                'Se connecter avec un compte employé de l’hôte',
                              )),
                            ),
                          ],
                          if (_hostEmployee != null) ...[
                            const SizedBox(height: 12),
                            ListTile(
                              leading: const Icon(Icons.verified_user_outlined),
                              title: Text(_hostEmployee!['full_name']?.toString() ?? ''),
                              subtitle: Text(_hostEmployee!['username']?.toString() ?? ''),
                              contentPadding: EdgeInsets.zero,
                            ),
                            const SizedBox(height: 12),
                            if (_runtimeBootstrap != null) ...[
                              _buildHostRuntimeSummary(context),
                              const SizedBox(height: 12),
                            ],
                            SizedBox(
                              height: 430,
                              child: DefaultTabController(
                                length: 4,
                                child: Column(
                                  children: [
                                    TabBar(
                                      isScrollable: true,
                                      tabs: [
                                        Tab(text: tr('المنتجات', 'Products', 'Produits')),
                                        Tab(text: tr('المخزون', 'Inventory', 'Stock')),
                                        Tab(text: tr('المستندات', 'Documents', 'Documents')),
                                        Tab(text: tr('العملاء والموردون', 'Parties', 'Tiers')),
                                      ],
                                    ),
                                    Expanded(
                                      child: TabBarView(
                                        children: [
                                          RemoteProductCatalogScreen(
                                            language: widget.language,
                                          ),
                                          RemoteInventoryStatusScreen(
                                            language: widget.language,
                                          ),
                                          RemoteDocumentsScreen(
                                            language: widget.language,
                                          ),
                                          RemotePartiesScreen(
                                            language: widget.language,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            OutlinedButton.icon(
                              onPressed: _employeeBusy ? null : _logoutEmployee,
                              icon: const Icon(Icons.logout),
                              label: Text(tr('تسجيل خروج الموظف','Sign out employee','Déconnexion employé')),
                            ),
                          ],
                          if (!_clientIsApproved)
                            Text(
                              tr(
                                'بانتظار اعتماد المسؤول لهذا الجهاز من المضيف.',
                                'Waiting for the administrator to approve this device on the host.',
                                'En attente de l’approbation de cet appareil par l’administrateur sur l’hôte.',
                              ),
                              style: TextStyle(color: Theme.of(context).colorScheme.error),
                            ),
                          const SizedBox(height: 8),
                          Text(
                            tr(
                              'المنتجات وأرصدة المخزون وسجل المستندات وقوائم العملاء والموردين تُقرأ من المضيف وفق صلاحيات الموظف. إنشاء المستندات والدفعات وكشوف الحساب والصندوق تبقى مغلقة حتى تنفيذها واختبارها.',
                              'Products, inventory balances, document history, and customer/supplier lists are read from the host according to employee permissions. Document creation, payments, statements, and cashbox remain disabled until their authorization and workflows are implemented and tested.',
                              'Les produits, les soldes de stock, l’historique des documents et les listes de clients/fournisseurs sont lus depuis l’hôte selon les autorisations de l’employé. La création de documents, les paiements, les relevés et la caisse restent désactivés jusqu’à leur mise en œuvre et leurs tests.',
                            ),
                            style: TextStyle(color: Theme.of(context).colorScheme.error),
                          ),
                        ],
                      ],
                      if (_startingHost) ...[
                        const SizedBox(height: 14),
                        const Center(child: CircularProgressIndicator()),
                      ],
                      if (_error != null) ...[
                        const SizedBox(height: 12),
                        SelectableText(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
