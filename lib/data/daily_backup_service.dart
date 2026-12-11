import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:workmanager/workmanager.dart';

import 'wms_database.dart';

const String _dailyBackupTask = 'naeemsoftWmsDailyBackup';
const String _dailyBackupUniqueName = 'naeemsoft-wms-daily-backup';

@pragma('vm:entry-point')
void dailyBackupCallbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    if (task != _dailyBackupTask) return true;
    try {
      WidgetsFlutterBinding.ensureInitialized();
      await DailyBackupService.createBackupIfDue(force: true);
      return true;
    } catch (_) {
      return false;
    }
  });
}

class DailyBackupService {
  DailyBackupService._();

  static Future<void> initialize() async {
    await Workmanager().initialize(dailyBackupCallbackDispatcher);
    await Workmanager().registerPeriodicTask(
      _dailyBackupUniqueName,
      _dailyBackupTask,
      frequency: const Duration(hours: 24),
      initialDelay: const Duration(hours: 24),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
    );
  }

  /// Creates a transactionally consistent SQLite snapshot of the complete WMS DB.
  /// The backup is stored in the app's private database directory.
  static Future<File?> createBackupIfDue({bool force = false}) async {
    final databaseRoot = await getDatabasesPath();
    final backupDirectory = Directory(p.join(databaseRoot, 'daily_backups'));
    if (!await backupDirectory.exists()) {
      await backupDirectory.create(recursive: true);
    }

    final existing = <File>[];
    await for (final entity in backupDirectory.list(followLinks: false)) {
      if (entity is File && p.basename(entity.path).startsWith('naeemsoft_wms_') &&
          entity.path.endsWith('.db')) {
        existing.add(entity);
      }
    }
    existing.sort((a, b) => b.path.compareTo(a.path));

    if (!force && existing.isNotEmpty) {
      final latestModified = await existing.first.lastModified();
      if (DateTime.now().difference(latestModified) < const Duration(hours: 24)) {
        return null;
      }
    }

    final now = DateTime.now();
    String two(int value) => value.toString().padLeft(2, '0');
    final stamp = '${now.year}${two(now.month)}${two(now.day)}_${two(now.hour)}${two(now.minute)}${two(now.second)}';
    final destination = p.join(backupDirectory.path, 'naeemsoft_wms_$stamp.db');
    final escapedDestination = destination.replaceAll("'", "''");

    final db = await WmsDatabase.instance.database;
    // VACUUM INTO takes a consistent SQLite snapshot, including committed WAL data.
    await db.execute("VACUUM INTO '$escapedDestination'");

    final backup = File(destination);
    if (!await backup.exists() || await backup.length() == 0) {
      throw StateError('Daily database backup was not created correctly');
    }

    final allBackups = <File>[];
    await for (final entity in backupDirectory.list(followLinks: false)) {
      if (entity is File && p.basename(entity.path).startsWith('naeemsoft_wms_') &&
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
