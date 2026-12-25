import test from "node:test";
import assert from "node:assert/strict";
import { createHash, generateKeyPairSync, sign } from "node:crypto";
import type { Pool } from "pg";
import {
  DeviceEnrollmentService,
} from "../src/device-enrollment-service.js";
import {
  encodeDeviceEnrollmentTranscript,
  fingerprintEd25519PublicKey,
} from "../src/device-enrollment-transcript.js";

class FakeClient {
  readonly statements: string[] = [];
  released = false;
  constructor(private readonly challengeRow?: Record<string, unknown>) {}
  async query(sql: string): Promise<{ rows: Record<string, unknown>[]; rowCount: number }> {
    this.statements.push(sql);
    if (sql.includes("SELECT c.challenge_hash")) {
      return { rows: this.challengeRow ? [this.challengeRow] : [], rowCount: this.challengeRow ? 1 : 0 };
    }
    return { rows: [], rowCount: sql.includes("UPDATE device_auth_challenges") ? 1 : 0 };
  }
  release(): void { this.released = true; }
}

function poolFor(client: FakeClient): Pool {
  return { connect: async () => client } as unknown as Pool;
}

test("rejects a device ID that does not match its Ed25519 public-key fingerprint", async () => {
  const client = new FakeClient();
  const service = new DeviceEnrollmentService(poolFor(client));
  await assert.rejects(
    service.redeemInvitation({
      invitationToken: "A".repeat(43),
      deviceId: "wrong-device-id",
      publicKey: Buffer.alloc(32, 7),
      deviceLabel: "Warehouse phone",
    }),
    /DEVICE_ID_FINGERPRINT_MISMATCH/,
  );
  assert.equal(client.statements.length, 0);
});

test("verifies the complete enrollment transcript and consumes the challenge", async () => {
  const pair = generateKeyPairSync("ed25519");
  const publicDer = pair.publicKey.export({ format: "der", type: "spki" }) as Buffer;
  const publicKey = publicDer.subarray(publicDer.length - 32);
  const fingerprint = fingerprintEd25519PublicKey(publicKey);
  const challenge = Buffer.from(Array.from({ length: 32 }, (_, i) => i + 1));
  const expiresAt = new Date(Math.floor((Date.now() + 60_000) / 1000) * 1000);
  const expiresAtUnixSeconds = BigInt(Math.floor(expiresAt.getTime() / 1000));
  const transcript = {
    challenge,
    tenantId: "tenant-001",
    warehouseId: "warehouse-001",
    deviceId: fingerprint,
    keyFingerprint: fingerprint,
    invitationId: "00000000-0000-4000-8000-000000000001",
    expiresAtUnixSeconds,
  };
  const signature = sign(null, encodeDeviceEnrollmentTranscript(transcript), pair.privateKey);
  const challengeRow = {
    challenge_hash: createHash("sha256").update(challenge).digest(),
    expires_at: expiresAt,
    invitation_id: transcript.invitationId,
    tenant_id: transcript.tenantId,
    warehouse_id: transcript.warehouseId,
    device_id: transcript.deviceId,
    public_key_ed25519: publicKey,
    key_fingerprint: fingerprint,
    status: "pending",
  };
  const client = new FakeClient(challengeRow);
  const service = new DeviceEnrollmentService(poolFor(client));

  await service.verifyEnrollmentProof({
    challengeId: "challenge-001",
    challenge,
    signature,
  });

  assert.ok(client.statements.some((sql) => sql.includes("UPDATE device_auth_challenges")));
  assert.equal(client.statements.at(-1), "COMMIT");
  assert.equal(client.released, true);
});

test("rolls back when the challenge signature is invalid", async () => {
  const pair = generateKeyPairSync("ed25519");
  const publicDer = pair.publicKey.export({ format: "der", type: "spki" }) as Buffer;
  const publicKey = publicDer.subarray(publicDer.length - 32);
  const fingerprint = fingerprintEd25519PublicKey(publicKey);
  const challenge = Buffer.alloc(32, 9);
  const expiresAt = new Date(Math.floor((Date.now() + 60_000) / 1000) * 1000);
  const challengeRow = {
    challenge_hash: createHash("sha256").update(challenge).digest(),
    expires_at: expiresAt,
    invitation_id: "00000000-0000-4000-8000-000000000002",
    tenant_id: "tenant-001",
    warehouse_id: "warehouse-001",
    device_id: fingerprint,
    public_key_ed25519: publicKey,
    key_fingerprint: fingerprint,
    status: "pending",
  };
  const client = new FakeClient(challengeRow);
  const service = new DeviceEnrollmentService(poolFor(client));

  await assert.rejects(
    service.verifyEnrollmentProof({
      challengeId: "challenge-002",
      challenge,
      signature: Buffer.alloc(64, 0),
    }),
    /ENROLLMENT_SIGNATURE_INVALID/,
  );
  assert.equal(client.statements.at(-1), "ROLLBACK");
  assert.equal(client.released, true);
});


test("createInvitation rejects a caller without an approved primary device", async () => {
  const client = new FakeClient();
  const service = new DeviceEnrollmentService(poolFor(client));
  await assert.rejects(
    service.createInvitation({
      tenantId: "tenant-001",
      warehouseId: "warehouse-001",
      primaryDeviceId: "device-not-primary",
      requestedRole: "cashier",
    }),
    /PRIMARY_NOT_AUTHORIZED/,
  );
  assert.equal(client.statements.at(-1), "ROLLBACK");
  assert.equal(client.released, true);
});

test("approvePendingDevice rejects a caller without an approved primary device", async () => {
  const client = new FakeClient();
  const service = new DeviceEnrollmentService(poolFor(client));
  await assert.rejects(
    service.approvePendingDevice({
      tenantId: "tenant-001",
      warehouseId: "warehouse-001",
      primaryDeviceId: "device-not-primary",
      targetDeviceId: "device-pending",
    }),
    /PRIMARY_NOT_AUTHORIZED/,
  );
  assert.equal(client.statements.at(-1), "ROLLBACK");
  assert.equal(client.released, true);
});
