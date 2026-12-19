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


  // Host-issued employee sessions are scoped to an approved physical device.
  // Only token hashes are stored; plaintext session tokens never enter SQLite.
  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_remote_sessions (
      session_id TEXT PRIMARY KEY,
      token_hash TEXT NOT NULL UNIQUE,
      user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
      device_id TEXT NOT NULL REFERENCES sync_devices(device_id) ON DELETE CASCADE,
      created_at TEXT NOT NULL,
      expires_at TEXT NOT NULL,
      revoked_at TEXT,
      last_seen_at TEXT NOT NULL
    )
  ''');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_sync_remote_sessions_device_user ON sync_remote_sessions(device_id,user_id,expires_at)');

  // Idempotency receipts are committed in the same SQLite transaction as the
  // business mutation by the future host command handler.
  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_command_receipts (
      device_id TEXT NOT NULL,
      request_uid TEXT NOT NULL,
      actor_id INTEGER NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
      command_type TEXT NOT NULL,
      payload_hash TEXT NOT NULL,
      response_json TEXT NOT NULL,
      created_at TEXT NOT NULL,
      PRIMARY KEY(device_id, request_uid)
    )
  ''');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_sync_command_receipts_created ON sync_command_receipts(created_at)');

  // Automatic failover foundations. These tables persist the standby order,
  // time-limited authority lease, and election claims. They do not enable
  // takeover by themselves; protected transport and quorum validation are
  // required before any caller may grant a lease or accept stock writes.
  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_device_priority (
      device_id TEXT PRIMARY KEY REFERENCES sync_devices(device_id) ON DELETE CASCADE,
      priority_rank INTEGER NOT NULL UNIQUE CHECK(priority_rank > 0),
      activated_at TEXT NOT NULL,
      is_eligible INTEGER NOT NULL DEFAULT 1 CHECK(is_eligible IN (0,1))
    )
  ''');

  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_authority_lease (
      lease_key TEXT PRIMARY KEY CHECK(lease_key = 'warehouse'),
      authority_device_id TEXT,
      fencing_epoch INTEGER NOT NULL DEFAULT 0 CHECK(fencing_epoch >= 0),
      acquired_at TEXT,
      expires_at TEXT,
      last_log_sequence INTEGER NOT NULL DEFAULT 0 CHECK(last_log_sequence >= 0),
      lease_status TEXT NOT NULL DEFAULT 'unassigned'
        CHECK(lease_status IN ('unassigned','active','expired','released'))
    )
  ''');
  await db.insert('sync_authority_lease', {
    'lease_key': 'warehouse',
    'fencing_epoch': 0,
    'last_log_sequence': 0,
    'lease_status': 'unassigned',
  }, conflictAlgorithm: ConflictAlgorithm.ignore);

  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_authority_claims (
      claim_uid TEXT PRIMARY KEY,
      candidate_device_id TEXT NOT NULL,
      observed_epoch INTEGER NOT NULL CHECK(observed_epoch >= 0),
      claim_started_at TEXT NOT NULL,
      claim_nonce_hash TEXT NOT NULL,
      claim_status TEXT NOT NULL DEFAULT 'pending'
        CHECK(claim_status IN ('pending','accepted','rejected','expired')),
      granted_epoch INTEGER,
      resolved_at TEXT
    )
  ''');
  await db.execute('CREATE INDEX IF NOT EXISTS idx_sync_authority_claims_status ON sync_authority_claims(claim_status, claim_started_at)');


  // Append-only journal: each stock movement and FIFO allocation is recorded
  // inside the same SQLite transaction as its source row. It is a replication
  // foundation only; it does not authorize a device or transmit data.
  await db.execute("""
    CREATE TABLE IF NOT EXISTS sync_warehouse_operation_log (
      sequence INTEGER PRIMARY KEY AUTOINCREMENT,
      event_uid TEXT NOT NULL UNIQUE,
      event_type TEXT NOT NULL CHECK(event_type IN ('stock_movement_created','stock_allocation_created')),
      entity_id INTEGER NOT NULL,
      document_id INTEGER NOT NULL,
      product_id INTEGER NOT NULL,
      direction TEXT,
      quantity_base REAL NOT NULL,
      batch_id INTEGER,
      movement_id INTEGER,
      created_at TEXT NOT NULL
    )
  """);
  await db.execute('CREATE INDEX IF NOT EXISTS idx_sync_warehouse_log_document ON sync_warehouse_operation_log(document_id,sequence)');
  await db.execute("""
    CREATE TRIGGER IF NOT EXISTS trg_sync_log_stock_movement_insert
    AFTER INSERT ON stock_movements
    BEGIN
      INSERT INTO sync_warehouse_operation_log(
        event_uid,event_type,entity_id,document_id,product_id,direction,
        quantity_base,movement_id,created_at
      ) VALUES(
        'movement:' || NEW.id,'stock_movement_created',NEW.id,NEW.document_id,
        NEW.product_id,NEW.direction,NEW.quantity_base,NEW.id,NEW.created_at
      );
    END
  """);
  await db.execute("""
    CREATE TRIGGER IF NOT EXISTS trg_sync_log_stock_allocation_insert
    AFTER INSERT ON stock_movement_allocations
    BEGIN
      INSERT INTO sync_warehouse_operation_log(
        event_uid,event_type,entity_id,document_id,product_id,
        quantity_base,batch_id,movement_id,created_at
      )
      SELECT 'allocation:' || NEW.id,'stock_allocation_created',NEW.id,
        m.document_id,m.product_id,NEW.quantity_base,NEW.batch_id,
        NEW.stock_movement_id,m.created_at
      FROM stock_movements m WHERE m.id=NEW.stock_movement_id;
    END
  """);

  await db.insert('sync_protocol_state', {
    'state_key': 'central_sequence',
    'state_value': '0',
  }, conflictAlgorithm: ConflictAlgorithm.ignore);
  await db.insert('sync_protocol_state', {
    'state_key': 'transaction_sync_protocol',
    'state_value': '1',
  }, conflictAlgorithm: ConflictAlgorithm.ignore);
}
