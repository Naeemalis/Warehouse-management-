-- Central WMS device registry metadata only; never warehouse transactions.
CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE TABLE IF NOT EXISTS tenants (
  tenant_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_code VARCHAR(80) NOT NULL UNIQUE,
  display_name VARCHAR(200) NOT NULL,
  status VARCHAR(16) NOT NULL DEFAULT 'active'
    CHECK (status IN ('active', 'suspended', 'closed')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS warehouses (
  tenant_id UUID NOT NULL REFERENCES tenants(tenant_id) ON DELETE RESTRICT,
  warehouse_id UUID NOT NULL DEFAULT gen_random_uuid(),
  display_name VARCHAR(200) NOT NULL,
  status VARCHAR(16) NOT NULL DEFAULT 'active'
    CHECK (status IN ('active', 'suspended', 'closed')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, warehouse_id)
);

CREATE TABLE IF NOT EXISTS enrolled_devices (
  tenant_id UUID NOT NULL,
  warehouse_id UUID NOT NULL,
  device_id VARCHAR(256) NOT NULL,
  public_key_ed25519 BYTEA NOT NULL CHECK (octet_length(public_key_ed25519) = 32),
  key_fingerprint CHAR(64) NOT NULL,
  device_label VARCHAR(120) NOT NULL,
  device_role VARCHAR(24) NOT NULL
    CHECK (device_role IN ('primary', 'manager', 'cashier', 'inventory')),
  status VARCHAR(16) NOT NULL DEFAULT 'pending'
    CHECK (status IN ('pending', 'approved', 'revoked', 'disabled')),
  approved_by_device_id VARCHAR(256),
  approved_at TIMESTAMPTZ,
  revoked_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_seen_at TIMESTAMPTZ,
  PRIMARY KEY (tenant_id, warehouse_id, device_id),
  UNIQUE (tenant_id, warehouse_id, key_fingerprint),
  FOREIGN KEY (tenant_id, warehouse_id)
    REFERENCES warehouses(tenant_id, warehouse_id) ON DELETE RESTRICT,
  CHECK ((status = 'approved' AND approved_at IS NOT NULL) OR status <> 'approved')
);

CREATE UNIQUE INDEX IF NOT EXISTS one_primary_device_per_warehouse_idx
  ON enrolled_devices (tenant_id, warehouse_id)
  WHERE device_role = 'primary' AND status <> 'revoked';

CREATE INDEX IF NOT EXISTS enrolled_devices_presence_idx
  ON enrolled_devices (tenant_id, warehouse_id, status, last_seen_at DESC);

CREATE TABLE IF NOT EXISTS device_auth_challenges (
  challenge_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  warehouse_id UUID NOT NULL,
  device_id VARCHAR(256) NOT NULL,
  challenge_hash BYTEA NOT NULL UNIQUE,
  expires_at TIMESTAMPTZ NOT NULL,
  consumed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  FOREIGN KEY (tenant_id, warehouse_id, device_id)
    REFERENCES enrolled_devices(tenant_id, warehouse_id, device_id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS device_auth_challenges_expiry_idx
  ON device_auth_challenges (expires_at) WHERE consumed_at IS NULL;

CREATE TABLE IF NOT EXISTS consumed_device_nonces (
  tenant_id UUID NOT NULL,
  warehouse_id UUID NOT NULL,
  device_id VARCHAR(256) NOT NULL,
  nonce_hash BYTEA NOT NULL,
  consumed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, warehouse_id, device_id, nonce_hash),
  FOREIGN KEY (tenant_id, warehouse_id, device_id)
    REFERENCES enrolled_devices(tenant_id, warehouse_id, device_id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS consumed_device_nonces_cleanup_idx
  ON consumed_device_nonces (consumed_at);
