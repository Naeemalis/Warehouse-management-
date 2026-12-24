import { createServer } from "node:http";
import { Pool } from "pg";
import { loadConfig } from "./config.js";

const config = loadConfig();
const pool = new Pool({
  connectionString: config.databaseUrl,
  ...(config.databaseSsl ? { ssl: { rejectUnauthorized: true } } : {}),
  max: 10, connectionTimeoutMillis: 5_000, idleTimeoutMillis: 30_000,
});

const server = createServer(async (request, response) => {
  if (request.method !== "GET" || request.url !== "/health") {
    response.writeHead(404, { "content-type": "application/json" });
    response.end(JSON.stringify({ error: "NOT_FOUND" }));
    return;
  }
  try {
    await pool.query("SELECT 1");
    response.writeHead(200, { "content-type": "application/json", "cache-control": "no-store" });
    response.end(JSON.stringify({ status: "ok", service: "naeemsoft-wms-signaling-registry" }));
  } catch {
    response.writeHead(503, { "content-type": "application/json", "cache-control": "no-store" });
    response.end(JSON.stringify({ status: "unavailable" }));
  }
});

server.listen(config.port, config.host, () => {
  process.stdout.write(`WMS signaling registry foundation listening on ${config.host}:${config.port}\n`);
});
async function shutdown(signal: string): Promise<void> {
  process.stdout.write(`Received ${signal}; shutting down\n`);
  server.close(async () => { await pool.end(); process.exit(0); });
  setTimeout(() => process.exit(1), 10_000).unref();
}
process.on("SIGINT", () => void shutdown("SIGINT"));
process.on("SIGTERM", () => void shutdown("SIGTERM"));
