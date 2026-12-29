import 'package:flutter/material.dart';

import 'data/daily_backup_service.dart';
import 'data/wms_database.dart';

/// Keeps a fresh installation from creating a local business database before
/// the user explicitly chooses to host a new warehouse.
class InstallationModeGate extends StatefulWidget {
  const InstallationModeGate({
    super.key,
    required this.hasExistingDatabase,
    required this.language,
    required this.onLanguage,
    required this.onHostReady,
    required this.child,
  });

  final bool hasExistingDatabase;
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

  String tr(String ar, String en, String fr) =>
      widget.language == 'ar' ? ar : (widget.language == 'fr' ? fr : en);

  Future<void> _createHost() async {
    if (_startingHost) return;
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
    if (widget.hasExistingDatabase || _hostSelected) return widget.child;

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
                        onPressed: _startingHost ? null : _createHost,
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
                            'لم يتم إنشاء قاعدة بيانات محلية. ربط الجهاز التابع وتسجيل الدخول عبر المضيف غير متاحين بعد؛ يجب أولاً إكمال قناة اتصال مشفّرة والتحقق من حساب الموظف على المضيف. لن نرسل كلمة المرور عبر الاتصال الحالي غير المشفّر.',
                            'No local business database has been created. Client enrollment and host-side employee authentication are not available yet. An encrypted connection and host-side authentication must be implemented first. Passwords will not be sent over the current unencrypted connection.',
                            'Aucune base métier locale n’a été créée. L’association du client et l’authentification auprès de l’hôte ne sont pas encore disponibles. Une connexion chiffrée et une authentification côté hôte doivent d’abord être mises en place. Aucun mot de passe ne sera envoyé via la connexion actuelle non chiffrée.',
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
