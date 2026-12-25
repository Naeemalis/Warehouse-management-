import test from "node:test";
import assert from "node:assert/strict";
import { createPublicKey, generateKeyPairSync, verify } from "node:crypto";
import type { Pool } from "pg";
import {
  ApprovedDeviceTokenService,
  DEVICE_SIGNALING_SCOPE,
  DEVICE_TOKEN_TTL_SECONDS,
  DeviceTokenSigner,
} from "../src/device-token.js";

function signerFixture(): DeviceTokenSigner {
  const pair = generateKeyPairSync("ed25519");
  return new DeviceTokenSigner({
    issuer: "https://issuer.naeemsoft.example",
    audience: "naeemsoft-wms-signaling",
    keyId: "test-key-01",
    privateKeyPem: pair.privateKey.export({ format: "pem", type: "pkcs8" }).toString(),
  });
}

test("creates a short-lived EdDSA JWT with tenant and device scope claims", () => {
  const signer = signerFixture();
  const issued = signer.signApprovedDevice({
    tenantId: "tenant-1",
    warehouseId: "warehouse-1",
    deviceId: "device-1",
    issuedAtUnixSeconds: 1_800_000_000,
  });
  const parts = issued.token.split(".");
  assert.equal(parts.length, 3);
  const header = JSON.parse(Buffer.from(parts[0]!, "base64url").toString("utf8"));
  const claims = JSON.parse(Buffer.from(parts[1]!, "base64url").toString("utf8"));
  assert.deepEqual(header, { alg: "EdDSA", typ: "JWT", kid: "test-key-01" });
  assert.equal(claims.iss, "https://issuer.naeemsoft.example");
  assert.equal(claims.aud, "naeemsoft-wms-signaling");
  assert.equal(claims.sub, "device-1");
  assert.equal(claims.tenant_id, "tenant-1");
  assert.equal(claims.warehouse_id, "warehouse-1");
  assert.deepEqual(claims.scope, [DEVICE_SIGNALING_SCOPE]);
  assert.equal(claims.exp - claims.iat, DEVICE_TOKEN_TTL_SECONDS);
  assert.equal(claims.token_use, "device");

  const publicJwk = signer.jwks().keys[0]!;
  const publicKey = createPublicKey({ key: publicJwk, format: "jwk" });
  assert.equal(
    verify(null, Buffer.from(`${parts[0]}.${parts[1]}`, "ascii"), publicKey,
      Buffer.from(parts[2]!, "base64url")),
    true,
  );
});

test("rejects non-Ed25519 signing keys", () => {
  const pair = generateKeyPairSync("rsa", { modulusLength: 2048 });
  assert.throws(() => new DeviceTokenSigner({
    issuer: "issuer",
    audience: "audience",
    keyId: "key-1",
    privateKeyPem: pair.privateKey.export({ format: "pem", type: "pkcs8" }).toString(),
  }), /must be Ed25519/);
});

test("approved-device token service refuses devices absent from active registry scope", async () => {
  const pool = {
    query: async () => ({ rows: [] }),
  } as unknown as Pool;
  const service = new ApprovedDeviceTokenService(pool, signerFixture());
  await assert.rejects(service.issueForApprovedDevice({
    tenantId: "tenant-1",
    warehouseId: "warehouse-1",
    deviceId: "revoked-device",
  }), /DEVICE_NOT_APPROVED_OR_SCOPE_INACTIVE/);
});

test("approved-device token service uses database time and approved registry state", async () => {
  let queryText = "";
  const pool = {
    query: async (sql: string) => {
      queryText = sql;
      return { rows: [{ issued_at: "1800000000" }] };
    },
  } as unknown as Pool;
  const service = new ApprovedDeviceTokenService(pool, signerFixture());
  const issued = await service.issueForApprovedDevice({
    tenantId: "tenant-1",
    warehouseId: "warehouse-1",
    deviceId: "device-1",
  });
  assert.match(queryText, /t\.status = 'active'/);
  assert.match(queryText, /w\.status = 'active'/);
  assert.match(queryText, /d\.status = 'approved'/);
  const claims = JSON.parse(Buffer.from(issued.token.split(".")[1]!, "base64url").toString("utf8"));
  assert.equal(claims.iat, 1_800_000_000);
  assert.equal(issued.expiresAtUnixSeconds, claims.exp);
});
