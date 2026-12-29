import 'package:flutter/material.dart';

import 'data/daily_backup_service.dart';
import 'data/wms_database.dart';

/// Keeps a fresh installation from creating a local business database before
/// the user explicitly chooses to host a new warehouse.
class InstallationModeGate extends StatefulWidget {
  const InstallationModeGate({
    super.key,
    required this.hasExistingDatabase,
    required this.isPairedClient,
    required this.language,
    required this.onLanguage,
    required this.onHostReady,
    required this.child,
  });

  final bool hasExistingDatabase;
  final bool isPairedClient;
  final String language;
  final ValueChanged<String> onLanguage;
  final VoidCallback onHostReady;
  final Widget child;

  @override
  State<InstallationModeGate> createState() => _InstallationModeGateState();
}

class _InstallationModeGateState extends State<InstallationModeGate> {
  bool _startingHost = false;
  bool _hostSelected = false;
  bool _clientSelected = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _clientSelected = widget.isPairedClient;
  }

  String tr(String ar, String en, String fr) =>
      widget.language == 'ar' ? ar : (widget.language == 'fr' ? fr : en);

  Future<void> _createHost() async {
    if (_startingHost || widget.isPairedClient) return;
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
      widget.onHostReady();
      if (mounted) setState(() => _hostSelected = true);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _startingHost = false);
    }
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
                        onPressed: (_startingHost || widget.isPairedClient) ? null : _createHost,
                        icon: const Icon(Icons.add_business_outlined),
                        label: Text(tr(
                          'التسجيل لأول مرة – إنشاء منشأة جديدة',
                          'First-time setup – create a new warehouse',
                          'Première configuration – créer un entrepôt',
                        )),
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: _startingHost ? null : () => setState(() {
                          _clientSelected = true;
                          _error = null;
                        }),
                        icon: const Icon(Icons.devices_other),
                        label: Text(tr(
                          'الدخول بحساب موجود – جهاز تابع',
                          'Sign in with an existing account – client device',
                          'Se connecter avec un compte existant – appareil client',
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
                            'يمكن اختيار لغة واجهة هذا الجهاز محلياً دون تغيير لغة بقية الأجهزة. إعدادات المنشأة وبياناتها تبقى موحدة على المضيف.',
                            'The interface language may be selected locally on this device without changing other devices. Organization settings and business data remain centralized on the host.',
                            'La langue de l’interface peut être choisie localement sur cet appareil sans modifier les autres appareils. Les paramètres et données de l’organisation restent centralisés sur l’hôte.',
                          ),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          tr(
                            widget.isPairedClient
                                ? 'هذا الجهاز مرتبط سابقاً بمضيف، لكن الاتصال الآمن لم يكتمل بعد. تم إيقاف فتح قاعدة البيانات المحلية القديمة حتى لا يعمل الجهاز على بيانات منفصلة أو قديمة. لن تُحذف القاعدة، ولن تُرسل أي كلمة مرور.'
                                : 'لم يتم إنشاء قاعدة بيانات محلية. ربط الجهاز التابع وتسجيل الدخول عبر المضيف غير متاحين بعد؛ يجب أولاً إكمال قناة اتصال مشفّرة والتحقق من حساب الموظف على المضيف. لن نرسل كلمة المرور عبر الاتصال الحالي غير المشفّر.',
                            widget.isPairedClient
                                ? 'This device was previously paired with a host, but secure transport is not ready. Opening its legacy local database is blocked to prevent separate or stale business data. The database is preserved and no password is sent.'
                                : 'No local business database has been created. Client enrollment and host-side employee authentication are not available yet. An encrypted connection and host-side authentication must be implemented first. Passwords will not be sent over the current unencrypted connection.',
                            widget.isPairedClient
                                ? 'Cet appareil était déjà associé à un hôte, mais le transport sécurisé n’est pas prêt. L’ouverture de son ancienne base locale est bloquée afin d’éviter des données métier séparées ou obsolètes. La base est conservée et aucun mot de passe n’est envoyé.'
                                : 'Aucune base métier locale n’a été créée. L’association du client et l’authentification auprès de l’hôte ne sont pas encore disponibles. Une connexion chiffrée et une authentification côté hôte doivent d’abord être mises en place. Aucun mot de passe ne sera envoyé via la connexion actuelle non chiffrée.',
                          ),
                          style: TextStyle(color: Theme.of(context).colorScheme.error),
                        ),
                        const SizedBox(height: 10),
                        TextButton(
                          onPressed: () => setState(() => _clientSelected = false),
                          child: Text(tr('العودة إلى الاختيار', 'Back to selection', 'Retour au choix')),
                        ),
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
