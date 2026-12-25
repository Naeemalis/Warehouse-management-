import { createHash, randomBytes, randomUUID } from "node:crypto";
import type { Pool, PoolClient } from "pg";
import { fingerprintEd25519PublicKey } from "./device-enrollment-transcript.js";

export type SecondaryDeviceRole = "manager" | "cashier" | "inventory";

export interface CreateInvitationInput {
  tenantId: string;
  warehouseId: string;
  primaryDeviceId: string;
  requestedRole: SecondaryDeviceRole;
}

export interface CreatedInvitation {
  invitationId: string;
  invitationToken: string;
  expiresAt: Date;
}

export interface RedeemInvitationInput {
  invitationToken: string;
  deviceId: string;
  publicKey: Uint8Array;
  deviceLabel: string;
}

export interface EnrollmentChallenge {
  invitationId: string;
  challengeId: string;
  tenantId: string;
  warehouseId: string;
  deviceId: string;
  keyFingerprint: string;
  challenge: Buffer;
  expiresAt: Date;
}

const INVITATION_TTL_MS = 10 * 60 * 1000;
const CHALLENGE_TTL_MS = 2 * 60 * 1000;
const IDENTIFIER = /^[A-Za-z0-9._:-]{1,256}$/;

function requireIdentifier(value: string, name: string): void {
  if (!IDENTIFIER.test(value)) throw new TypeError(`${name} is invalid`);
}

function hash(value: Uint8Array): Buffer {
  return createHash("sha256").update(value).digest();
}

async function inTransaction<T>(
  pool: Pool,
  operation: (client: PoolClient) => Promise<T>,
): Promise<T> {
  const client = await pool.connect();
  try {
    await client.query("BEGIN");
    const result = await operation(client);
    await client.query("COMMIT");
    return result;
  } catch (error) {
    await client.query("ROLLBACK");
    throw error;
  } finally {
    client.release();
  }
}

/**
 * Server-side invitation operations. Callers must authenticate the primary
 * before createInvitation; this service independently reloads and verifies
 * the primary record inside every transaction.
 */
export class DeviceEnrollmentService {
  constructor(private readonly pool: Pool) {}

  async createInvitation(input: CreateInvitationInput): Promise<CreatedInvitation> {
    requireIdentifier(input.tenantId, "tenantId");
    requireIdentifier(input.warehouseId, "warehouseId");
    requireIdentifier(input.primaryDeviceId, "primaryDeviceId");
    if (!["manager", "cashier", "inventory"].includes(input.requestedRole)) {
      throw new TypeError("requestedRole is invalid");
    }

    return inTransaction(this.pool, async (client) => {
      const primary = await client.query(
        `SELECT d.device_id
           FROM enrolled_devices d
           JOIN tenants t ON t.tenant_id = d.tenant_id AND t.status = 'active'
           JOIN warehouses w ON w.tenant_id = d.tenant_id
                            AND w.warehouse_id = d.warehouse_id
                            AND w.status = 'active'
          WHERE d.tenant_id = $1 AND d.warehouse_id = $2
            AND d.device_id = $3 AND d.device_role = 'primary'
            AND d.status = 'approved'
          FOR UPDATE OF d`,
        [input.tenantId, input.warehouseId, input.primaryDeviceId],
      );
      if (primary.rowCount !== 1) throw new Error("PRIMARY_NOT_AUTHORIZED");

      const invitationId = randomUUID();
      const invitationToken = randomBytes(32).toString("base64url");
      const expiresAt = new Date(Date.now() + INVITATION_TTL_MS);
      await client.query(
        `INSERT INTO device_enrollment_invitations
          (invitation_id, tenant_id, warehouse_id, created_by_device_id,
           requested_role, invitation_token_hash, expires_at)
         VALUES ($1, $2, $3, $4, $5, $6, $7)`,
        [invitationId, input.tenantId, input.warehouseId, input.primaryDeviceId,
          input.requestedRole, hash(Buffer.from(invitationToken, "utf8")), expiresAt],
      );
      return { invitationId, invitationToken, expiresAt };
    });
  }

  async redeemInvitation(input: RedeemInvitationInput): Promise<EnrollmentChallenge> {
    if (typeof input.invitationToken !== "string" ||
        !/^[A-Za-z0-9_-]{40,64}$/.test(input.invitationToken)) {
      throw new TypeError("invitationToken is invalid");
    }
    requireIdentifier(input.deviceId, "deviceId");
    if (input.publicKey.length !== 32) throw new TypeError("publicKey must be 32 bytes");
    if (typeof input.deviceLabel !== "string" ||
        input.deviceLabel.trim().length < 1 || input.deviceLabel.length > 120) {
      throw new TypeError("deviceLabel must contain 1 to 120 characters");
    }

    const publicKey = Buffer.from(input.publicKey);
    const keyFingerprint = fingerprintEd25519PublicKey(publicKey);
    if (input.deviceId !== keyFingerprint) {
      throw new Error("DEVICE_ID_FINGERPRINT_MISMATCH");
    }

    return inTransaction(this.pool, async (client) => {
      const invitationResult = await client.query<{
        invitation_id: string; tenant_id: string; warehouse_id: string;
        created_by_device_id: string; requested_role: SecondaryDeviceRole;
        status: string; expires_at: Date;
      }>(
        `SELECT invitation_id, tenant_id, warehouse_id, created_by_device_id,
                requested_role, status, expires_at
           FROM device_enrollment_invitations
          WHERE invitation_token_hash = $1
          FOR UPDATE`,
        [hash(Buffer.from(input.invitationToken, "utf8"))],
      );
      const invitation = invitationResult.rows[0];
      if (!invitation || invitation.status !== "open" ||
          new Date(invitation.expires_at).getTime() <= Date.now()) {
        throw new Error("INVITATION_INVALID_OR_EXPIRED");
      }

      const primary = await client.query(
        `SELECT d.device_id
           FROM enrolled_devices d
           JOIN tenants t ON t.tenant_id = d.tenant_id AND t.status = 'active'
           JOIN warehouses w ON w.tenant_id = d.tenant_id
                            AND w.warehouse_id = d.warehouse_id
                            AND w.status = 'active'
          WHERE d.tenant_id = $1 AND d.warehouse_id = $2
            AND d.device_id = $3 AND d.device_role = 'primary'
            AND d.status = 'approved'
          FOR UPDATE OF d`,
        [invitation.tenant_id, invitation.warehouse_id, invitation.created_by_device_id],
      );
      if (primary.rowCount !== 1) throw new Error("INVITATION_CREATOR_NOT_AUTHORIZED");

      await client.query(
        `INSERT INTO enrolled_devices
          (tenant_id, warehouse_id, device_id, public_key_ed25519,
           key_fingerprint, device_label, device_role, status)
         VALUES ($1, $2, $3, $4, $5, $6, $7, 'pending')`,
        [invitation.tenant_id, invitation.warehouse_id, input.deviceId, publicKey,
          keyFingerprint, input.deviceLabel.trim(), invitation.requested_role],
      );

      const challenge = randomBytes(32);
      const challengeId = randomUUID();
      const expiresAt = new Date(Math.min(
        Date.now() + CHALLENGE_TTL_MS,
        new Date(invitation.expires_at).getTime(),
      ));
      await client.query(
        `INSERT INTO device_auth_challenges
          (challenge_id, tenant_id, warehouse_id, device_id, challenge_hash,
           expires_at, invitation_id)
         VALUES ($1, $2, $3, $4, $5, $6, $7)`,
        [challengeId, invitation.tenant_id, invitation.warehouse_id, input.deviceId,
          hash(challenge), expiresAt, invitation.invitation_id],
      );
      const consumed = await client.query(
        `UPDATE device_enrollment_invitations
            SET status = 'consumed', consumed_at = now(), consumed_by_device_id = $2
          WHERE invitation_id = $1 AND status = 'open'`,
        [invitation.invitation_id, input.deviceId],
      );
      if (consumed.rowCount !== 1) throw new Error("INVITATION_ALREADY_CONSUMED");

      return {
        invitationId: invitation.invitation_id,
        challengeId,
        tenantId: invitation.tenant_id,
        warehouseId: invitation.warehouse_id,
        deviceId: input.deviceId,
        keyFingerprint,
        challenge,
        expiresAt,
      };
    });
  }
}
