import 'package:sqflite/sqflite.dart';

/// Stable catalog identities and an append-only change cursor.
/// This is storage groundwork only: it does not expose catalog data over the
/// network. The transport must authenticate peers before consuming this log.
Future<void> createProductCatalogSyncSchema(DatabaseExecutor db) async {
  final productColumns = await db.rawQuery('PRAGMA table_info(products)');
  if (!productColumns.any((row) => row['name'] == 'sync_uid')) {
    await db.execute('ALTER TABLE products ADD COLUMN sync_uid TEXT');
  }

  final unitColumns = await db.rawQuery('PRAGMA table_info(product_units)');
  if (!unitColumns.any((row) => row['name'] == 'sync_uid')) {
    await db.execute('ALTER TABLE product_units ADD COLUMN sync_uid TEXT');
  }

  // Backfill legacy rows without changing local integer IDs or foreign keys.
  await db.execute("""
    UPDATE products
    SET sync_uid=lower(hex(randomblob(16)))
    WHERE sync_uid IS NULL OR trim(sync_uid)=''
  """);
  await db.execute("""
    UPDATE product_units
    SET sync_uid=lower(hex(randomblob(16)))
    WHERE sync_uid IS NULL OR trim(sync_uid)=''
  """);

  await db.execute('CREATE UNIQUE INDEX IF NOT EXISTS ux_products_sync_uid ON products(sync_uid)');
  await db.execute('CREATE UNIQUE INDEX IF NOT EXISTS ux_product_units_sync_uid ON product_units(sync_uid)');

  await db.execute("""
    CREATE TABLE IF NOT EXISTS sync_catalog_changes (
      sequence INTEGER PRIMARY KEY AUTOINCREMENT,
      event_uid TEXT NOT NULL UNIQUE,
      entity_type TEXT NOT NULL CHECK(entity_type IN ('product','product_unit')),
      entity_sync_uid TEXT NOT NULL,
      product_sync_uid TEXT NOT NULL,
      change_type TEXT NOT NULL CHECK(change_type IN ('upsert','deactivate')),
      changed_at TEXT NOT NULL
    )
  """);
  await db.execute('CREATE INDEX IF NOT EXISTS idx_sync_catalog_changes_product ON sync_catalog_changes(product_sync_uid,sequence)');

  await db.execute("""
    CREATE TRIGGER IF NOT EXISTS trg_products_catalog_insert
    AFTER INSERT ON products
    BEGIN
      UPDATE products SET sync_uid=lower(hex(randomblob(16)))
        WHERE id=NEW.id AND (sync_uid IS NULL OR trim(sync_uid)='');
      INSERT INTO sync_catalog_changes(
        event_uid,entity_type,entity_sync_uid,product_sync_uid,change_type,changed_at
      )
      SELECT 'product:' || sync_uid || ':' || lower(hex(randomblob(8))),
        'product',sync_uid,sync_uid,
        CASE WHEN is_active=1 AND approval_status='approved' THEN 'upsert' ELSE 'deactivate' END,
        COALESCE(updated_at,created_at)
      FROM products WHERE id=NEW.id;
    END
  """);

  await db.execute("""
    CREATE TRIGGER IF NOT EXISTS trg_products_catalog_update
    AFTER UPDATE OF code,name,category,base_unit_name,tracking_mode,
      purchase_price_minor,issue_price_minor,min_stock_base,is_active,
      approval_status,updated_at ON products
    WHEN OLD.code IS NOT NEW.code OR OLD.name IS NOT NEW.name
      OR OLD.category IS NOT NEW.category
      OR OLD.base_unit_name IS NOT NEW.base_unit_name
      OR OLD.tracking_mode IS NOT NEW.tracking_mode
      OR OLD.purchase_price_minor IS NOT NEW.purchase_price_minor
      OR OLD.issue_price_minor IS NOT NEW.issue_price_minor
      OR OLD.min_stock_base IS NOT NEW.min_stock_base
      OR OLD.is_active IS NOT NEW.is_active
      OR OLD.approval_status IS NOT NEW.approval_status
      OR OLD.updated_at IS NOT NEW.updated_at
    BEGIN
      INSERT INTO sync_catalog_changes(
        event_uid,entity_type,entity_sync_uid,product_sync_uid,change_type,changed_at
      )
      VALUES(
        'product:' || NEW.sync_uid || ':' || lower(hex(randomblob(8))),
        'product',NEW.sync_uid,NEW.sync_uid,
        CASE WHEN NEW.is_active=1 AND NEW.approval_status='approved' THEN 'upsert' ELSE 'deactivate' END,
        NEW.updated_at
      );
    END
  """);

  await db.execute("""
    CREATE TRIGGER IF NOT EXISTS trg_product_units_catalog_insert
    AFTER INSERT ON product_units
    BEGIN
      UPDATE product_units SET sync_uid=lower(hex(randomblob(16)))
        WHERE id=NEW.id AND (sync_uid IS NULL OR trim(sync_uid)='');
      INSERT INTO sync_catalog_changes(
        event_uid,entity_type,entity_sync_uid,product_sync_uid,change_type,changed_at
      )
      SELECT 'unit:' || u.sync_uid || ':' || lower(hex(randomblob(8))),
        'product_unit',u.sync_uid,p.sync_uid,'upsert',COALESCE(u.created_at,p.updated_at)
      FROM product_units u JOIN products p ON p.id=u.product_id
      WHERE u.id=NEW.id AND p.is_active=1 AND p.approval_status='approved';
    END
  """);

  await db.execute("""
    CREATE TRIGGER IF NOT EXISTS trg_product_units_catalog_update
    AFTER UPDATE OF unit_name,factor_to_base,sort_order,sale_price_minor,
      is_purchase_unit,is_active ON product_units
    WHEN OLD.unit_name IS NOT NEW.unit_name
      OR OLD.factor_to_base IS NOT NEW.factor_to_base
      OR OLD.sort_order IS NOT NEW.sort_order
      OR OLD.sale_price_minor IS NOT NEW.sale_price_minor
      OR OLD.is_purchase_unit IS NOT NEW.is_purchase_unit
      OR OLD.is_active IS NOT NEW.is_active
    BEGIN
      INSERT INTO sync_catalog_changes(
        event_uid,entity_type,entity_sync_uid,product_sync_uid,change_type,changed_at
      )
      SELECT 'unit:' || NEW.sync_uid || ':' || lower(hex(randomblob(8))),
        'product_unit',NEW.sync_uid,p.sync_uid,
        CASE WHEN NEW.is_active=1 THEN 'upsert' ELSE 'deactivate' END,
        COALESCE(NEW.created_at,p.updated_at)
      FROM products p WHERE p.id=NEW.product_id
        AND p.is_active=1 AND p.approval_status='approved';
    END
  """);
}
