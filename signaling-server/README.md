# NaeemSoft-WMS Signaling Server

Independent Node.js + TypeScript service for the future WSS rendezvous plane.

## Current stage

This commit establishes the central PostgreSQL device-registry schema and a minimal service health endpoint. It is deliberately not yet a production signaling server:

- No WSS upgrade is enabled.
- No JWT issuer/JWKS integration is configured.
- No device enrollment or primary-device approval endpoint is exposed.
- No SDP/ICE routing is enabled.
- No STUN/TURN credentials are issued.
- No warehouse transaction or SQLite data is accepted.

The service must remain unavailable for signaling until the authentication contract and enrollment flow are implemented and tested.

## Requirements

- Node.js 22 or newer.
- PostgreSQL 15 or newer.
- A private PostgreSQL database per deployment environment.

## Local setup

    cp .env.example .env
    npm install
    npm test
    npm run typecheck
    npm run dev

Set a real PostgreSQL URL in the environment before starting. Never commit .env, database passwords, private keys, access tokens, or TURN secrets.

Health endpoint: GET /health. It returns 200 only when PostgreSQL answers SELECT 1.

## Database migration

Apply migrations/001_device_registry.sql using a trusted database migration process. Do not run migrations automatically from the public HTTP server.

## Tenant isolation

Every enrolled device is keyed by the composite identity (tenant_id, warehouse_id, device_id). Public-key fingerprints are unique within a warehouse. A device identity supplied by a client is not trusted until authenticated and matched to this server-owned registry.

## Next required gate

Define and implement the trusted NaeemSoft device-token issuer and challenge-signature enrollment/approval flow. Only after its issuer, audience, claims, revocation semantics, and primary-device approval are tested may WSS session routing be added.
