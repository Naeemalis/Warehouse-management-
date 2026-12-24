export interface ServerConfig {
  host: string;
  port: number;
  databaseUrl: string;
  databaseSsl: boolean;
}

function required(env: NodeJS.ProcessEnv, key: string): string {
  const value = env[key]?.trim();
  if (!value) throw new Error(`Missing required environment variable: ${key}`);
  return value;
}

export function loadConfig(env: NodeJS.ProcessEnv = process.env): ServerConfig {
  const rawPort = env.PORT?.trim() || "8789";
  if (!/^[0-9]{1,5}$/.test(rawPort)) throw new Error("PORT must be an integer from 1 to 65535");
  const port = Number(rawPort);
  if (!Number.isInteger(port) || port < 1 || port > 65535) {
    throw new Error("PORT must be an integer from 1 to 65535");
  }
  const databaseUrl = required(env, "DATABASE_URL");
  let parsed: URL;
  try { parsed = new URL(databaseUrl); }
  catch { throw new Error("DATABASE_URL must be a valid PostgreSQL URL"); }
  if (parsed.protocol !== "postgres:" && parsed.protocol !== "postgresql:") {
    throw new Error("DATABASE_URL must be a PostgreSQL URL using postgres:// or postgresql://");
  }
  const sslValue = (env.DATABASE_SSL || "false").toLowerCase();
  if (sslValue !== "true" && sslValue !== "false") {
    throw new Error("DATABASE_SSL must be true or false");
  }
  return {
    host: env.HOST?.trim() || "127.0.0.1",
    port, databaseUrl, databaseSsl: sslValue === "true",
  };
}
