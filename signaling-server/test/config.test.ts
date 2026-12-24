import test from "node:test";
import assert from "node:assert/strict";
import { loadConfig } from "../src/config.js";

const validEnv = {
  HOST: "127.0.0.1", PORT: "8789",
  DATABASE_URL: "postgresql://user:pass@localhost:5432/wms",
  DATABASE_SSL: "false",
};
test("loads valid PostgreSQL server configuration", () => {
  assert.deepEqual(loadConfig(validEnv), {
    host: "127.0.0.1", port: 8789,
    databaseUrl: validEnv.DATABASE_URL, databaseSsl: false,
  });
});
test("rejects missing database URL", () => {
  assert.throws(() => loadConfig({}), /DATABASE_URL/);
});
test("rejects non-PostgreSQL database URLs", () => {
  assert.throws(() => loadConfig({ ...validEnv, DATABASE_URL: "https://example.com" }), /PostgreSQL URL/);
});
test("rejects invalid ports", () => {
  assert.throws(() => loadConfig({ ...validEnv, PORT: "70000" }), /PORT/);
  assert.throws(() => loadConfig({ ...validEnv, PORT: "abc" }), /PORT/);
});
test("rejects invalid SSL configuration", () => {
  assert.throws(() => loadConfig({ ...validEnv, DATABASE_SSL: "sometimes" }), /DATABASE_SSL/);
});
