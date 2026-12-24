import { createHash, createPublicKey, verify } from "node:crypto";

export interface DeviceEnrollmentTranscriptInput {
  challenge: Uint8Array;
  tenantId: string;
  warehouseId: string;
  deviceId: string;
  keyFingerprint: string;
  invitationId: string;
  expiresAtUnixSeconds: bigint;
}

const DOMAIN = Buffer.from("NaeemSoft-WMS/device-enrollment/v1\0", "utf8");
const PROTOCOL_VERSION = 1;
const MAX_FIELD_BYTES = 256;
const ED25519_SPKI_PREFIX = Buffer.from("302a300506032b6570032100", "hex");

function uint16(value: number): Buffer {
  if (!Number.isInteger(value) || value < 0 || value > 0xffff) {
    throw new RangeError("Transcript field length is outside uint16");
  }
  const result = Buffer.alloc(2);
  result.writeUInt16BE(value);
  return result;
}

function encodeField(value: string, label: string): Buffer {
  if (typeof value !== "string" || value.length === 0) {
    throw new TypeError(`${label} must be a non-empty string`);
  }
  const bytes = Buffer.from(value, "utf8");
  if (bytes.length > MAX_FIELD_BYTES) {
    throw new RangeError(`${label} exceeds 256 UTF-8 bytes`);
  }
  return Buffer.concat([uint16(bytes.length), bytes]);
}

export function encodeDeviceEnrollmentTranscript(
  input: DeviceEnrollmentTranscriptInput,
): Buffer {
  if (input.challenge.length !== 32) {
    throw new RangeError("Enrollment challenge must contain exactly 32 bytes");
  }
  if (!/^[a-f0-9]{64}$/.test(input.keyFingerprint)) {
    throw new TypeError("Key fingerprint must be 64 lowercase hexadecimal characters");
  }
  if (input.expiresAtUnixSeconds < 1n || input.expiresAtUnixSeconds > 0xffffffffffffffffn) {
    throw new RangeError("Enrollment expiry must fit a positive uint64");
  }

  const expiry = Buffer.alloc(8);
  expiry.writeBigUInt64BE(input.expiresAtUnixSeconds);
  return Buffer.concat([
    DOMAIN,
    uint16(PROTOCOL_VERSION),
    Buffer.from(input.challenge),
    encodeField(input.tenantId, "tenantId"),
    encodeField(input.warehouseId, "warehouseId"),
    encodeField(input.deviceId, "deviceId"),
    encodeField(input.keyFingerprint, "keyFingerprint"),
    encodeField(input.invitationId, "invitationId"),
    expiry,
  ]);
}

export function verifyDeviceEnrollmentSignature(input: {
  transcript: DeviceEnrollmentTranscriptInput;
  signature: Uint8Array;
  publicKey: Uint8Array;
}): boolean {
  if (input.signature.length !== 64 || input.publicKey.length !== 32) return false;
  try {
    const key = createPublicKey({
      key: Buffer.concat([ED25519_SPKI_PREFIX, Buffer.from(input.publicKey)]),
      format: "der",
      type: "spki",
    });
    const message = encodeDeviceEnrollmentTranscript(input.transcript);
    return verify(null, message, key, Buffer.from(input.signature));
  } catch {
    return false;
  }
}

export function fingerprintEd25519PublicKey(publicKey: Uint8Array): string {
  if (publicKey.length !== 32) throw new RangeError("Ed25519 public key must contain 32 bytes");
  return createHash("sha256").update(publicKey).digest("hex");
}
