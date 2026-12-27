import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:workmanager/workmanager.dart';

import 'wms_database.dart';
import 'device_sync_service.dart';

const String _dailyBackupTask = 'naeemsoftWmsDailyBackup';
const String _dailyBackupUniqueName = 'naeemsoft-wms-daily-backup';

@pragma('vm:entry-point')
void dailyBackupCallbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    if (task != _dailyBackupTask) return true;
    try {
      WidgetsFlutterBinding.ensureInitialized();
      await DailyBackupService.createBackupIfDue();
      // A client retries its newest archive whenever the periodic worker runs.
      try { await DeviceSyncService.instance.uploadLatestBackup(); } catch (_) {}
      return true;
    } catch (_) {
      return false;
    }
  });
}

/// Creates verified, transactionally consistent SQLite snapshots.
/// Each phone backs up its own local database; the main phone remains the
/// authoritative device in the three-device setup.
class DailyBackupService {
  DailyBackupService._();
  static Timer? _desktopBackupTimer;

  static Future<void> initialize() async {
    // Workmanager is mobile-only. Keep a lightweight desktop timer while the
    // application is running; startup also checks immediately, so a missed
    // interval while Windows was shut down is handled on the next launch.
    if (Platform.isWindows) {
      _desktopBackupTimer ??= Timer.periodic(const Duration(hours: 1), (_) async {
        try {
          await createBackupIfDue();
        } catch (_) {
          // A later interval or the next startup retries the backup.
        }
      });
      return;
    }
    if (!Platform.isAndroid) return;
    await Workmanager().initialize(dailyBackupCallbackDispatcher);
    await Workmanager().registerPeriodicTask(
      _dailyBackupUniqueName,
      _dailyBackupTask,
      frequency: const Duration(hours: 24),
      initialDelay: const Duration(hours: 24),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
    );
  }

  static Future<File?> createBackupIfDue() async {
    final databaseRoot = await WmsDatabase.databaseDirectoryPath();
    final backupDirectory = Directory(p.join(databaseRoot, 'daily_backups'));
    if (!await backupDirectory.exists()) {
      await backupDirectory.create(recursive: true);
    }

    final existing = <File>[];
    await for (final entity in backupDirectory.list(followLinks: false)) {
      if (entity is File &&
          p.basename(entity.path).startsWith('naeemsoft_wms_') &&
          entity.path.endsWith('.db')) {
        existing.add(entity);
      }
    }
    existing.sort((a, b) => b.path.compareTo(a.path));

    if (existing.isNotEmpty) {
      final latestModified = await existing.first.lastModified();
      if (DateTime.now().difference(latestModified) < const Duration(hours: 24)) {
        return null;
      }
    }

    final now = DateTime.now().toUtc();
    String two(int value) => value.toString().padLeft(2, '0');
    String three(int value) => value.toString().padLeft(3, '0');
    final stamp = '${now.year}${two(now.month)}${two(now.day)}_'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}'
        '${three(now.millisecond)}';
    final destination = p.join(backupDirectory.path, 'naeemsoft_wms_$stamp.db');
    final escapedDestination = destination.replaceAll("'", "''");

    final db = await WmsDatabase.instance.database;
    // VACUUM INTO creates a consistent snapshot, including committed WAL data.
    await db.execute("VACUUM INTO '$escapedDestination'");

    final backup = File(destination);
    if (!await backup.exists() || await backup.length() == 0) {
      throw StateError('Daily database backup was not created correctly');
    }

    // Verify that SQLite can open and check the generated backup.
    final verificationDb = await openDatabase(destination, readOnly: true);
    try {
      final check = await verificationDb.rawQuery('PRAGMA quick_check');
      if (check.isEmpty || check.first.values.first != 'ok') {
        throw StateError('Daily database backup failed SQLite integrity check');
      }
    } finally {
      await verificationDb.close();
    }

    final allBackups = <File>[];
    await for (final entity in backupDirectory.list(followLinks: false)) {
      if (entity is File &&
          p.basename(entity.path).startsWith('naeemsoft_wms_') &&
          entity.path.endsWith('.db')) {
        allBackups.add(entity);
      }
    }
    allBackups.sort((a, b) => b.path.compareTo(a.path));
    for (final oldBackup in allBackups.skip(30)) {
      await oldBackup.delete();
    }
    return backup;
  }
}
