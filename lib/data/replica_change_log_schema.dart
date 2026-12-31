import 'package:sqflite/sqflite.dart';

/// Captures committed business-row changes for the warehouse replica feed.
///
/// Authentication and identity tables are deliberately excluded: employee
/// sessions must be issued by the host and password hashes must not be copied
/// through the ordinary business-data replication channel.
Future<void> createReplicaChangeLogSchema(DatabaseExecutor db) async {
  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_replica_change_log (
      sequence INTEGER PRIMARY KEY AUTOINCREMENT,
      event_uid TEXT NOT NULL UNIQUE,
      table_name TEXT NOT NULL,
      operation TEXT NOT NULL CHECK(operation IN ('insert','update','delete')),
      primary_key_json TEXT NOT NULL,
      row_json TEXT,
      created_at TEXT NOT NULL
    )
  ''');
  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_replica_peer_cursors (
      peer_device_id TEXT PRIMARY KEY,
      acknowledged_sequence INTEGER NOT NULL DEFAULT 0,
      updated_at TEXT NOT NULL
    )
  ''');
  await db.execute('''
    CREATE INDEX IF NOT EXISTS idx_sync_replica_changes_sequence
    ON sync_replica_change_log(sequence)
  ''');
  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_replica_row_state (
      table_name TEXT NOT NULL,
      primary_key_json TEXT NOT NULL,
      payload_hash TEXT NOT NULL,
      last_sequence INTEGER NOT NULL,
      PRIMARY KEY(table_name,primary_key_json)
    )
  ''');
  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_replica_conflicts (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      sequence INTEGER NOT NULL UNIQUE,
      table_name TEXT NOT NULL,
      primary_key_json TEXT NOT NULL,
      local_payload_json TEXT,
      remote_payload_json TEXT,
      status TEXT NOT NULL DEFAULT 'open'
        CHECK(status IN ('open','resolved','dismissed')),
      created_at TEXT NOT NULL,
      resolved_at TEXT
    )
  ''');

  // Keep local authentication, device credentials, settings, and protocol
  // tables out of the commercial replication stream.
  const excluded = <String>{
    'android_metadata',
    'app_settings',
    'users',
    'roles',
    'permissions',
    'role_permissions',
    'user_permissions',
    'user_sessions',
    'sync_devices',
    'sync_replica_change_log',
    'sync_replica_peer_cursors',
  };

  final tables = await db.rawQuery('''
    SELECT name FROM sqlite_master
    WHERE type='table' AND name NOT LIKE 'sqlite_%'
    ORDER BY name
  ''');

  for (final tableRow in tables) {
    final table = tableRow['name'] as String;
    if (excluded.contains(table) || table.startsWith('sync_')) continue;

    final columns = await db.rawQuery('PRAGMA table_info("$table")');
    final primaryKeyColumns = columns
        .where((column) => (column['pk'] as int? ?? 0) > 0)
        .toList()
      ..sort((a, b) => (a['pk'] as int).compareTo(b['pk'] as int));
    if (primaryKeyColumns.isEmpty) continue;

    final replicatedColumns = columns
        .map((column) => column['name'] as String)
        .where((name) => !{
          'password_hash',
          'password_salt',
          'token_hash',
        }.contains(name))
        .toList();
    if (replicatedColumns.isEmpty) continue;

    String quote(String identifier) => '"${identifier.replaceAll('"', '""')}"';
    String jsonObject(String prefix, List<String> names) {
      final pairs = <String>[];
      for (final name in names) {
        pairs.add("'$name'");
        pairs.add('$prefix.${quote(name)}');
      }
      return 'json_object(${pairs.join(',')})';
    }

    final tableSql = quote(table);
    final pkNames = primaryKeyColumns
        .map((column) => column['name'] as String)
        .toList();
    final oldKey = jsonObject('OLD', pkNames);
    final newKey = jsonObject('NEW', pkNames);
    final newRow = jsonObject('NEW', replicatedColumns);
    final guard = "COALESCE((SELECT state_value FROM sync_protocol_state "
        "WHERE state_key='replica_mode'),'host')='host' AND "
        "COALESCE((SELECT state_value FROM sync_protocol_state "
        "WHERE state_key='replica_apply'),'0')!='1'";

    final triggerBase = 'trg_replica_${table.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '_')}';
    await db.execute('''
      CREATE TRIGGER IF NOT EXISTS ${quote('${triggerBase}_insert')}
      AFTER INSERT ON $tableSql
      WHEN $guard
      BEGIN
        INSERT INTO sync_replica_change_log(
          event_uid,table_name,operation,primary_key_json,row_json,created_at
        ) VALUES(
          lower(hex(randomblob(16))),'$table','insert',$newKey,$newRow,
          strftime('%Y-%m-%dT%H:%M:%fZ','now')
        );
      END
    ''');
    await db.execute('''
      CREATE TRIGGER IF NOT EXISTS ${quote('${triggerBase}_update')}
      AFTER UPDATE ON $tableSql
      WHEN $guard
      BEGIN
        INSERT INTO sync_replica_change_log(
          event_uid,table_name,operation,primary_key_json,row_json,created_at
        ) VALUES(
          lower(hex(randomblob(16))),'$table','update',$newKey,$newRow,
          strftime('%Y-%m-%dT%H:%M:%fZ','now')
        );
      END
    ''');
    // Seed a one-time baseline so a newly paired phone can build a complete
    // replica before it starts consuming incremental changes.
    await db.execute('''
      INSERT INTO sync_replica_change_log(
        event_uid,table_name,operation,primary_key_json,row_json,created_at
      )
      SELECT lower(hex(randomblob(16))),'$table','insert',
        ${jsonObject('baseline', pkNames)},
        ${jsonObject('baseline', replicatedColumns)},
        strftime('%Y-%m-%dT%H:%M:%fZ','now')
      FROM (
        SELECT * FROM $tableSql
      ) AS baseline
      WHERE NOT EXISTS (
        SELECT 1 FROM sync_replica_change_log
        WHERE table_name='$table'
      )
    ''');
    await db.execute('''
      CREATE TRIGGER IF NOT EXISTS ${quote('${triggerBase}_delete')}
      AFTER DELETE ON $tableSql
      WHEN $guard
      BEGIN
        INSERT INTO sync_replica_change_log(
          event_uid,table_name,operation,primary_key_json,row_json,created_at
        ) VALUES(
          lower(hex(randomblob(16))),'$table','delete',$oldKey,NULL,
          strftime('%Y-%m-%dT%H:%M:%fZ','now')
        );
      END
    ''');
  }
}
