import { createHash, randomBytes, randomUUID, timingSafeEqual } from "node:crypto";
import type { Pool, PoolClient } from "pg";
import { fingerprintEd25519PublicKey, verifyDeviceEnrollmentSignature } from "./device-enrollment-transcript.js";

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
  expiresAtUnixSeconds: string;
}

export interface ApprovePendingDeviceInput {
  tenantId: string;
  warehouseId: string;
  primaryDeviceId: string;
  targetDeviceId: string;
}

export interface VerifyEnrollmentProofInput {
  challengeId: string;
  challenge: Uint8Array;
  signature: Uint8Array;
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
      const inserted = await client.query<{ expires_at: Date }>(
        `INSERT INTO device_enrollment_invitations
          (invitation_id, tenant_id, warehouse_id, created_by_device_id,
           requested_role, invitation_token_hash, expires_at)
         VALUES ($1, $2, $3, $4, $5, $6,
                 now() + ($7 * interval '1 millisecond'))
         RETURNING expires_at`,
        [invitationId, input.tenantId, input.warehouseId, input.primaryDeviceId,
          input.requestedRole, hash(Buffer.from(invitationToken, "utf8")), INVITATION_TTL_MS],
      );
      const expiresAt = inserted.rows[0]?.expires_at;
      if (!expiresAt) throw new Error("INVITATION_EXPIRY_NOT_RETURNED");
      return { invitationId, invitationToken, expiresAt: new Date(expiresAt) };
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
        status: string; expires_at: Date; is_unexpired: boolean;
      }>(
        `SELECT invitation_id, tenant_id, warehouse_id, created_by_device_id,
                requested_role, status, expires_at, expires_at > now() AS is_unexpired
           FROM device_enrollment_invitations
          WHERE invitation_token_hash = $1
          FOR UPDATE`,
        [hash(Buffer.from(input.invitationToken, "utf8"))],
      );
      const invitation = invitationResult.rows[0];
      if (!invitation || invitation.status !== "open" || !invitation.is_unexpired) {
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
      const challengeExpiry = await client.query<{ expires_at: Date }>(
        `SELECT LEAST(now() + ($1 * interval '1 millisecond'), $2::timestamptz) AS expires_at`,
        [CHALLENGE_TTL_MS, invitation.expires_at],
      );
      const expiresAt = challengeExpiry.rows[0]?.expires_at;
      if (!expiresAt) throw new Error("CHALLENGE_EXPIRY_NOT_RETURNED");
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
        expiresAtUnixSeconds: String(Math.floor(expiresAt.getTime() / 1000)),
      };
    });
  }

  /** Approves a proof-verified pending device by the active primary only. */
  async approvePendingDevice(input: ApprovePendingDeviceInput): Promise<void> {
    requireIdentifier(input.tenantId, "tenantId");
    requireIdentifier(input.warehouseId, "warehouseId");
    requireIdentifier(input.primaryDeviceId, "primaryDeviceId");
    requireIdentifier(input.targetDeviceId, "targetDeviceId");
    if (input.primaryDeviceId === input.targetDeviceId) throw new Error("PRIMARY_CANNOT_APPROVE_ITSELF");
    await inTransaction(this.pool, async (client) => {
      const primary = await client.query(
        "SELECT d.device_id FROM enrolled_devices d " +
        "JOIN tenants t ON t.tenant_id = d.tenant_id AND t.status = 'active' " +
        "JOIN warehouses w ON w.tenant_id = d.tenant_id AND w.warehouse_id = d.warehouse_id AND w.status = 'active' " +
        "WHERE d.tenant_id = $1 AND d.warehouse_id = $2 AND d.device_id = $3 " +
        "AND d.device_role = 'primary' AND d.status = 'approved' FOR UPDATE OF d",
        [input.tenantId, input.warehouseId, input.primaryDeviceId],
      );
      if (primary.rowCount !== 1) throw new Error("PRIMARY_NOT_AUTHORIZED");
      const target = await client.query(
        "SELECT d.device_id FROM enrolled_devices d " +
        "WHERE d.tenant_id = $1 AND d.warehouse_id = $2 AND d.device_id = $3 " +
        "AND d.status = 'pending' AND EXISTS (SELECT 1 FROM device_auth_challenges c " +
        "WHERE c.tenant_id = d.tenant_id AND c.warehouse_id = d.warehouse_id " +
        "AND c.device_id = d.device_id AND c.consumed_at IS NOT NULL) FOR UPDATE OF d",
        [input.tenantId, input.warehouseId, input.targetDeviceId],
      );
      if (target.rowCount !== 1) throw new Error("DEVICE_NOT_PROOF_VERIFIED_PENDING");
      const updated = await client.query(
        "UPDATE enrolled_devices SET status = 'approved', approved_by_device_id = $4, approved_at = now() " +
        "WHERE tenant_id = $1 AND warehouse_id = $2 AND device_id = $3 AND status = 'pending'",
        [input.tenantId, input.warehouseId, input.targetDeviceId, input.primaryDeviceId],
      );
      if (updated.rowCount !== 1) throw new Error("DEVICE_APPROVAL_RACE");
    });
  }

  /** Verifies proof of possession and consumes the challenge exactly once.
   * Successful proof deliberately leaves the device pending for primary approval.
   */
  async verifyEnrollmentProof(input: VerifyEnrollmentProofInput): Promise<void> {
    requireIdentifier(input.challengeId, "challengeId");
    if (input.challenge.length !== 32) throw new TypeError("challenge must be 32 bytes");
    if (input.signature.length !== 64) throw new TypeError("signature must be 64 bytes");

    await inTransaction(this.pool, async (client) => {
      const result = await client.query<{
        challenge_hash: Buffer; expires_at: Date; invitation_id: string;
        tenant_id: string; warehouse_id: string; device_id: string;
        public_key_ed25519: Buffer; key_fingerprint: string; status: string;
      }>(
        `SELECT c.challenge_hash, c.expires_at, c.invitation_id,
                c.tenant_id, c.warehouse_id, c.device_id,
                d.public_key_ed25519, d.key_fingerprint, d.status
           FROM device_auth_challenges c
           JOIN enrolled_devices d
             ON d.tenant_id = c.tenant_id AND d.warehouse_id = c.warehouse_id
            AND d.device_id = c.device_id
          WHERE c.challenge_id = $1 AND c.consumed_at IS NULL
            AND c.expires_at > now()
          FOR UPDATE OF c, d`,
        [input.challengeId],
      );
      const row = result.rows[0];
      if (!row || row.status !== "pending" || !row.invitation_id) {
        throw new Error("CHALLENGE_INVALID_OR_EXPIRED");
      }
      const suppliedHash = hash(input.challenge);
      if (row.challenge_hash.length !== suppliedHash.length ||
          !timingSafeEqual(row.challenge_hash, suppliedHash)) {
        throw new Error("CHALLENGE_MISMATCH");
      }
      const expiresAtUnixSeconds = BigInt(Math.floor(new Date(row.expires_at).getTime() / 1000));
      const valid = verifyDeviceEnrollmentSignature({
        transcript: {
          challenge: input.challenge,
          tenantId: row.tenant_id,
          warehouseId: row.warehouse_id,
          deviceId: row.device_id,
          keyFingerprint: row.key_fingerprint.trim(),
          invitationId: row.invitation_id,
          expiresAtUnixSeconds,
        },
        signature: input.signature,
        publicKey: row.public_key_ed25519,
      });
      if (!valid) throw new Error("ENROLLMENT_SIGNATURE_INVALID");
      const consumed = await client.query(
        `UPDATE device_auth_challenges SET consumed_at = now()
          WHERE challenge_id = $1 AND consumed_at IS NULL AND expires_at > now()`,
        [input.challengeId],
      );
      if (consumed.rowCount !== 1) throw new Error("CHALLENGE_ALREADY_CONSUMED");
    });
  }
}
