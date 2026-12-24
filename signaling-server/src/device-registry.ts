import type { Pool } from "pg";

export type DeviceStatus = "pending" | "approved" | "revoked" | "disabled";
export interface EnrolledDevice {
  tenantId: string;
  warehouseId: string;
  deviceId: string;
  publicKey: Buffer;
  status: DeviceStatus;
}

/** Reads server-owned enrollment records; request JSON is never an identity source. */
export class DeviceRegistry {
  constructor(private readonly pool: Pool) {}

  async findDevice(input: {
    tenantId: string; warehouseId: string; deviceId: string;
  }): Promise<EnrolledDevice | null> {
    const result = await this.pool.query<{
      tenant_id: string; warehouse_id: string; device_id: string;
      public_key_ed25519: Buffer; status: DeviceStatus;
    }>(
      `SELECT tenant_id, warehouse_id, device_id, public_key_ed25519, status
         FROM enrolled_devices
        WHERE tenant_id = $1 AND warehouse_id = $2 AND device_id = $3
        LIMIT 1`,
      [input.tenantId, input.warehouseId, input.deviceId],
    );
    const row = result.rows[0];
    if (!row) return null;
    return {
      tenantId: row.tenant_id, warehouseId: row.warehouse_id,
      deviceId: row.device_id, publicKey: row.public_key_ed25519, status: row.status,
    };
  }
}
