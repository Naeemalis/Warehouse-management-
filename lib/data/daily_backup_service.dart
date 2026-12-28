import 'dart:io';

import 'package:workmanager/workmanager.dart';

const String _dailyBackupTask = 'naeemsoftWmsDailyBackup';
const String _dailyBackupUniqueName = 'naeemsoft-wms-daily-backup';

/// Legacy callback retained for installations that still have a previously
/// scheduled worker. It intentionally performs no backup work.
@pragma('vm:entry-point')
void dailyBackupCallbackDispatcher() {
  Workmanager().executeTask((task, inputData) async => true);
}

/// Disables the legacy daily backup worker on upgraded Android installations.
/// Existing archive files are left untouched; no new backups are created.
class DailyBackupService {
  DailyBackupService._();

  static Future<void> initialize() async {
    if (!Platform.isAndroid) return;
    await Workmanager().initialize(dailyBackupCallbackDispatcher);
    await Workmanager().cancelByUniqueName(_dailyBackupUniqueName);
  }
}
