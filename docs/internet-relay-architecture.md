# Internet relay architecture for NaeemSoft WMS

## Purpose

Provide Internet connectivity for the existing WMS host phone and paired clients without inbound port forwarding at the warehouse, a public warehouse IP, or a VPN.

The host phone remains the sole authoritative owner of the warehouse SQLite database. The relay is a transport broker only. It must never store warehouse tables, invoices, inventory balances, cashbox balances, employee passwords, or business snapshots.

## Required topology

Client WMS app -- HTTPS/WSS --> Public Relay <-- outbound WSS -- Host WMS app

The host establishes an outbound authenticated persistent tunnel to the relay. Client requests are routed through that tunnel to the host's existing gateway. The relay must not accept arbitrary target hosts or become a general-purpose proxy.

## Security requirements

- Public endpoint uses a valid CA-issued TLS certificate; reject cleartext HTTP.
- Host authenticates to relay with a provisioned, revocable relay credential.
- Pairing invitations are short-lived, single-use, rate-limited, and bound to one warehouse host session.
- Client devices retain their own device credential; every business request is authenticated and authorized by the host.
- Relay routes only opaque, bounded request/response frames for an authenticated warehouse session.
- Enforce message size limits, connection quotas, request timeouts, heartbeat expiry, and replay/idempotency controls.
- Do not log request bodies, passwords, bearer tokens, pairing codes, or financial/business payloads.
- Host remains authoritative for employee permissions, device approval/revocation, and every database write.
- If the host tunnel is unavailable, clients fail closed. No local business writes or independent stock/cashbox state are permitted.

## Protocol contract

1. Host opens WSS to the configured relay endpoint and authenticates using a host-specific credential.
2. Relay assigns a random opaque warehouse route identifier. It must not be derived from a business name or user identity.
3. Host reports tunnel health and renews its lease; relay expires stale routes.
4. Client pairs using relay URL, route identifier, and a short-lived pairing invitation. Relay forwards the pairing exchange to the host.
5. Every client API request is forwarded over the host tunnel. The host runs its existing /v1/... handler and returns its response through the same correlation ID.
6. Host validates device token, employee session, permissions, request schema, and idempotency key. Relay authorization is never a substitute for host authorization.
7. On disconnect, requests fail with a retryable unavailable response; writes are retried only with the same idempotency key.

## Required application changes

- Add a host-side outbound tunnel lifecycle with reconnect/backoff and secure credential storage.
- Add a relay transport adapter to the client HTTP layer. Do not pass the relay URL to the current direct-host TLS pinning code: its current pin represents the host's self-signed certificate and it currently restricts endpoints to port 8787.
- Use normal CA validation for the public relay TLS endpoint, plus authenticated host-to-relay tunnel identity.
- Keep direct LAN/Wi-Fi/Hotspot transport unchanged.
- Keep Internet relay configuration in the in-app Devices & Linking screen.
- Do not claim Internet mode is operational until the relay is deployed and end-to-end host/client integration tests pass.

## Deployment prerequisites

A real public DNS name, server/VPS or managed container host, TLS certificate, persistent process/service, firewall policy, monitoring, and securely provisioned host credential are required. These cannot be fabricated or supplied by a source-code commit.