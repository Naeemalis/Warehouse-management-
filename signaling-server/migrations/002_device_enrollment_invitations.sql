-- One-time, warehouse-scoped invitations for secondary device enrollment.
-- Raw invitation tokens are never stored; invitation_token_hash is SHA-256(token).

CREATE TABLE IF NOT EXISTS device_enrollment_invitations (
  invitation_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  warehouse_id UUID NOT NULL,
  created_by_device_id VARCHAR(256) NOT NULL,
  requested_role VARCHAR(24) NOT NULL
    CHECK (requested_role IN ('manager', 'cashier', 'inventory')),
  invitation_token_hash BYTEA NOT NULL UNIQUE
    CHECK (octet_length(invitation_token_hash) = 32),
  status VARCHAR(16) NOT NULL DEFAULT 'open'
    CHECK (status IN ('open', 'consumed', 'revoked')),
  expires_at TIMESTAMPTZ NOT NULL,
  consumed_at TIMESTAMPTZ,
  consumed_by_device_id VARCHAR(256),
  revoked_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),

  FOREIGN KEY (tenant_id, warehouse_id)
    REFERENCES warehouses(tenant_id, warehouse_id) ON DELETE RESTRICT,
  FOREIGN KEY (tenant_id, warehouse_id, created_by_device_id)
    REFERENCES enrolled_devices(tenant_id, warehouse_id, device_id) ON DELETE RESTRICT,
  FOREIGN KEY (tenant_id, warehouse_id, consumed_by_device_id)
    REFERENCES enrolled_devices(tenant_id, warehouse_id, device_id) ON DELETE RESTRICT,

  CHECK (expires_at > created_at),
  CHECK (
    (status = 'consumed' AND consumed_at IS NOT NULL AND consumed_by_device_id IS NOT NULL)
    OR
    (status <> 'consumed' AND consumed_at IS NULL AND consumed_by_device_id IS NULL)
  ),
  CHECK (
    (status = 'revoked' AND revoked_at IS NOT NULL)
    OR
    (status <> 'revoked' AND revoked_at IS NULL)
  )
);

CREATE INDEX IF NOT EXISTS device_enrollment_invitations_creator_idx
  ON device_enrollment_invitations
    (tenant_id, warehouse_id, created_by_device_id, created_at DESC);

CREATE INDEX IF NOT EXISTS device_enrollment_invitations_expiry_idx
  ON device_enrollment_invitations (expires_at)
  WHERE status = 'open';

-- An invitation can create at most one challenge. The device row is inserted
-- as pending in the same transaction that consumes the invitation.
ALTER TABLE device_auth_challenges
  ADD COLUMN IF NOT EXISTS invitation_id UUID;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conname = 'device_auth_challenges_invitation_fk'
       AND conrelid = 'device_auth_challenges'::regclass
  ) THEN
    ALTER TABLE device_auth_challenges
      ADD CONSTRAINT device_auth_challenges_invitation_fk
      FOREIGN KEY (invitation_id)
      REFERENCES device_enrollment_invitations(invitation_id)
      ON DELETE RESTRICT;
  END IF;
END $$;

CREATE UNIQUE INDEX IF NOT EXISTS device_auth_challenges_invitation_idx
  ON device_auth_challenges (invitation_id)
  WHERE invitation_id IS NOT NULL;
