import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import 'data/daily_backup_service.dart';
import 'data/device_sync_service.dart';
import 'data/wms_database.dart';
import 'remote_warehouse_workspace.dart';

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
  String? _clientStatus;
  bool _clientIsApproved = false;
  bool _employeeBusy = false;
  Map<String,Object?>? _hostEmployee;
  Map<String,Object?>? _runtimeBootstrap;
  final TextEditingController _employeeUsername = TextEditingController();
  final TextEditingController _employeePassword = TextEditingController();
  String? _error;

  @override
  void initState() {
    super.initState();
    _pairedClient = widget.isPairedClient;
    if (_pairedClient) {
      _clientStatus = tr(
        'لم يبدأ الاتصال بعد. اضغط «فحص حالة الاتصال» عند رغبتك.',
        'Not connected yet. Press “Check connection status” when you are ready.',
        'Pas encore connecté. Appuyez sur « Vérifier la connexion » lorsque vous êtes prêt.',
      );
    }
  }

  String tr(String ar, String en, String fr) =>
      widget.language == 'ar' ? ar : (widget.language == 'fr' ? fr : en);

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
    _employeeUsername.dispose();
    _employeePassword.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.hasExistingDatabase || widget.isPairedClient || _hostSelected) {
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
