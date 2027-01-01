import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import 'data/daily_backup_service.dart';
import 'data/device_sync_service.dart';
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
  bool _pairedClient = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _pairedClient = widget.isPairedClient;
  }

  String tr(String ar, String en, String fr) =>
      widget.language == 'ar' ? ar : (widget.language == 'fr' ? fr : en);

  Future<void> _createHost() async {
    if (_startingHost || widget.isPairedClient || _pairedClient) return;
    setState(() {
      _startingHost = true;
      _error = null;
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
