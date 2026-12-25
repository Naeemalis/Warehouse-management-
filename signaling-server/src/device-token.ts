import {
  createPrivateKey,
  createPublicKey,
  randomUUID,
  sign,
  type KeyObject,
} from "node:crypto";
import type { Pool } from "pg";

export const DEVICE_TOKEN_TTL_SECONDS = 300;
export const DEVICE_SIGNALING_SCOPE = "device:signaling:connect";

export interface DeviceTokenIssuerConfig {
  issuer: string;
  audience: string;
  keyId: string;
  privateKeyPem: string;
}

export interface DeviceTokenClaims {
  iss: string;
  aud: string;
  sub: string;
  tenant_id: string;
  warehouse_id: string;
  device_id: string;
  scope: string[];
  iat: number;
  nbf: number;
  exp: number;
  jti: string;
  token_use: "device";
}

function encode(value: unknown): string {
  return Buffer.from(JSON.stringify(value), "utf8").toString("base64url");
}

function requireNonEmpty(value: string, field: string): void {
  if (typeof value !== "string" || value.trim().length === 0 || value.length > 512) {
    throw new TypeError(`${field} must be a non-empty string of at most 512 characters`);
  }
}

export class DeviceTokenSigner {
  private readonly privateKey: KeyObject;
  private readonly publicKey: KeyObject;

  constructor(private readonly config: DeviceTokenIssuerConfig) {
    requireNonEmpty(config.issuer, "issuer");
    requireNonEmpty(config.audience, "audience");
    requireNonEmpty(config.keyId, "keyId");
    if (typeof config.privateKeyPem !== "string" || config.privateKeyPem.trim().length === 0 || config.privateKeyPem.length > 16_384) {\n      throw new TypeError("privateKeyPem must be a non-empty PEM string of at most 16384 characters");\n    }
    this.privateKey = createPrivateKey(config.privateKeyPem);
    if (this.privateKey.asymmetricKeyType !== "ed25519") {
      throw new TypeError("Device token signing key must be Ed25519");
    }
    this.publicKey = createPublicKey(this.privateKey);
  }

  signApprovedDevice(input: {
    tenantId: string;
    warehouseId: string;
    deviceId: string;
    issuedAtUnixSeconds: number;
  }): { token: string; claims: DeviceTokenClaims } {
    requireNonEmpty(input.tenantId, "tenantId");
    requireNonEmpty(input.warehouseId, "warehouseId");
    requireNonEmpty(input.deviceId, "deviceId");
    if (!Number.isSafeInteger(input.issuedAtUnixSeconds) || input.issuedAtUnixSeconds < 1) {
      throw new TypeError("issuedAtUnixSeconds must be a positive safe integer");
    }
    const issuedAt = input.issuedAtUnixSeconds;
    const claims: DeviceTokenClaims = {
      iss: this.config.issuer,
      aud: this.config.audience,
      sub: input.deviceId,
      tenant_id: input.tenantId,
      warehouse_id: input.warehouseId,
      device_id: input.deviceId,
      scope: [DEVICE_SIGNALING_SCOPE],
      iat: issuedAt,
      nbf: issuedAt,
      exp: issuedAt + DEVICE_TOKEN_TTL_SECONDS,
      jti: randomUUID(),
      token_use: "device",
    };
    const signingInput = `${encode({ alg: "EdDSA", typ: "JWT", kid: this.config.keyId })}.${encode(claims)}`;
    const signature = sign(null, Buffer.from(signingInput, "ascii"), this.privateKey);
    return { token: `${signingInput}.${signature.toString("base64url")}`, claims };
  }

  jwks(): { keys: Array<Record<string, string>> } {
    const jwk = this.publicKey.export({ format: "jwk" });
    if (typeof jwk.x !== "string") throw new Error("Ed25519_PUBLIC_KEY_EXPORT_FAILED");
    return {
      keys: [{
        kty: "OKP",
        crv: "Ed25519",
        x: jwk.x,
        use: "sig",
        alg: "EdDSA",
        kid: this.config.keyId,
      }],
    };
  }
}

/** Issues a short-lived token only after reloading approved device state from PostgreSQL. */
export class ApprovedDeviceTokenService {
  constructor(
    private readonly pool: Pool,
    private readonly signer: DeviceTokenSigner,
  ) {}

  async issueForApprovedDevice(input: {
    tenantId: string;
    warehouseId: string;
    deviceId: string;
  }): Promise<{ token: string; expiresAtUnixSeconds: number }> {
    requireNonEmpty(input.tenantId, "tenantId");
    requireNonEmpty(input.warehouseId, "warehouseId");
    requireNonEmpty(input.deviceId, "deviceId");
    const result = await this.pool.query<{ issued_at: string | number }>(
      `SELECT floor(extract(epoch FROM now()))::bigint AS issued_at
         FROM enrolled_devices d
         JOIN tenants t ON t.tenant_id = d.tenant_id AND t.status = 'active'
         JOIN warehouses w ON w.tenant_id = d.tenant_id
                          AND w.warehouse_id = d.warehouse_id
                          AND w.status = 'active'
        WHERE d.tenant_id = $1 AND d.warehouse_id = $2
          AND d.device_id = $3 AND d.status = 'approved'`,
      [input.tenantId, input.warehouseId, input.deviceId],
    );
    const row = result.rows[0];
    if (!row) throw new Error("DEVICE_NOT_APPROVED_OR_SCOPE_INACTIVE");
    const issuedAtUnixSeconds = Number(row.issued_at);
    const issued = this.signer.signApprovedDevice({ ...input, issuedAtUnixSeconds });
    return {
      token: issued.token,
      expiresAtUnixSeconds: issued.claims.exp,
    };
  }
}
