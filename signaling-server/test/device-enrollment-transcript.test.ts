import test from "node:test";
import assert from "node:assert/strict";
import { generateKeyPairSync, sign } from "node:crypto";
import {
  encodeDeviceEnrollmentTranscript,
  fingerprintEd25519PublicKey,
  verifyDeviceEnrollmentSignature,
} from "../src/device-enrollment-transcript.js";

const fixture = {
  challenge: Buffer.from(Array.from({ length: 32 }, (_, index) => index)),
  tenantId: "tenant-001",
  warehouseId: "warehouse-001",
  deviceId: "device-001",
  keyFingerprint: "a".repeat(64),
  invitationId: "invite-001",
  expiresAtUnixSeconds: 1893456000n,
};

const expectedHex = "4e6165656d536f66742d574d532f6465766963652d656e726f6c6c6d656e742f7631000001000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f000a74656e616e742d303031000d77617265686f7573652d303031000a6465766963652d303031004061616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161000a696e766974652d3030310000000070dbd880";

test("matches the Flutter enrollment transcript v1 test vector", () => {
  assert.equal(encodeDeviceEnrollmentTranscript(fixture).toString("hex"), expectedHex);
});

test("verifies an Ed25519 signature over the complete enrollment transcript", () => {
  const pair = generateKeyPairSync("ed25519");
  const publicDer = pair.publicKey.export({ format: "der", type: "spki" }) as Buffer;
  const rawPublicKey = publicDer.subarray(publicDer.length - 32);
  const fingerprint = fingerprintEd25519PublicKey(rawPublicKey);
  const transcript = { ...fixture, keyFingerprint: fingerprint };
  const bytes = encodeDeviceEnrollmentTranscript(transcript);
  const signature = sign(null, bytes, pair.privateKey);

  assert.equal(verifyDeviceEnrollmentSignature({
    transcript, signature, publicKey: rawPublicKey,
  }), true);
  assert.equal(verifyDeviceEnrollmentSignature({
    transcript: { ...transcript, warehouseId: "another-warehouse" },
    signature, publicKey: rawPublicKey,
  }), false);
});

test("rejects wrong public-key and signature lengths", () => {
  assert.equal(verifyDeviceEnrollmentSignature({
    transcript: fixture, signature: Buffer.alloc(63), publicKey: Buffer.alloc(32),
  }), false);
  assert.equal(verifyDeviceEnrollmentSignature({
    transcript: fixture, signature: Buffer.alloc(64), publicKey: Buffer.alloc(31),
  }), false);
});
