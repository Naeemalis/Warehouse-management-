import 'package:sqflite/sqflite.dart';

/// Durable protocol storage for transaction-based, bidirectional device sync.
/// This schema is intentionally additive: it does not replicate business rows
/// or alter the existing integer primary keys and foreign-key relationships.
Future<void> createTransactionSyncSchema(DatabaseExecutor db) async {
  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_protocol_state (
      state_key TEXT PRIMARY KEY,
      state_value TEXT NOT NULL
    )
  ''');

  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_entity_identity (
      entity_type TEXT NOT NULL,
      origin_device_id TEXT NOT NULL,
      local_id TEXT NOT NULL,
      sync_uid TEXT NOT NULL UNIQUE,
      central_id TEXT,
      created_at TEXT NOT NULL,
      PRIMARY KEY (entity_type, origin_device_id, local_id)
    )
  ''');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_sync_entity_uid ON sync_entity_identity(sync_uid)');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_sync_entity_central ON sync_entity_identity(entity_type, central_id)');

  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_transaction_outbox (
      transaction_uid TEXT PRIMARY KEY,
      origin_device_id TEXT NOT NULL,
      local_sequence INTEGER NOT NULL,
      transaction_type TEXT NOT NULL,
      schema_version INTEGER NOT NULL,
      actor_id TEXT,
      created_at TEXT NOT NULL,
      payload_json TEXT NOT NULL,
      status TEXT NOT NULL DEFAULT 'pending'
        CHECK(status IN ('pending','in_flight','accepted','conflict','rejected')),
      attempts INTEGER NOT NULL DEFAULT 0,
      last_attempt_at TEXT,
      last_error TEXT,
      central_sequence INTEGER,
      UNIQUE(origin_device_id, local_sequence)
    )
  ''');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_sync_outbox_delivery ON sync_transaction_outbox(status, local_sequence)');

  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_transaction_inbox (
      transaction_uid TEXT PRIMARY KEY,
      origin_device_id TEXT NOT NULL,
      received_at TEXT NOT NULL,
      transaction_type TEXT NOT NULL,
      schema_version INTEGER NOT NULL,
      payload_hash TEXT NOT NULL,
      payload_json TEXT NOT NULL,
      status TEXT NOT NULL DEFAULT 'received'
        CHECK(status IN ('received','accepted','conflict','rejected')),
      central_sequence INTEGER UNIQUE,
      result_json TEXT,
      processed_at TEXT
    )
  ''');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_sync_inbox_status ON sync_transaction_inbox(status, received_at)');

  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_peer_cursors (
      peer_device_id TEXT PRIMARY KEY,
      last_pulled_central_sequence INTEGER NOT NULL DEFAULT 0,
      last_acknowledged_central_sequence INTEGER NOT NULL DEFAULT 0,
      updated_at TEXT NOT NULL
    )
  ''');

  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_tombstones (
      tombstone_uid TEXT PRIMARY KEY,
      entity_type TEXT NOT NULL,
      entity_sync_uid TEXT NOT NULL,
      origin_device_id TEXT NOT NULL,
      deleted_at TEXT NOT NULL,
      transaction_uid TEXT NOT NULL
    )
  ''');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_sync_tombstones_entity ON sync_tombstones(entity_type, entity_sync_uid)');

  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_conflicts (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      transaction_uid TEXT NOT NULL UNIQUE,
      origin_device_id TEXT NOT NULL,
      conflict_type TEXT NOT NULL,
      details TEXT NOT NULL,
      status TEXT NOT NULL DEFAULT 'open'
        CHECK(status IN ('open','resolving','resolved','dismissed')),
      resolution_json TEXT,
      created_at TEXT NOT NULL,
      resolved_at TEXT
    )
  ''');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_sync_conflicts_status ON sync_conflicts(status, created_at)');

  await db.insert('sync_protocol_state', {
    'state_key': 'central_sequence',
    'state_value': '0',
  }, conflictAlgorithm: ConflictAlgorithm.ignore);
  await db.insert('sync_protocol_state', {
    'state_key': 'transaction_sync_protocol',
    'state_value': '1',
  }, conflictAlgorithm: ConflictAlgorithm.ignore);
}
