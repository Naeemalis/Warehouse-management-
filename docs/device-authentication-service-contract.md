# NaeemSoft-WMS Device Authentication Service Contract

## Status

Design contract only. No production token issuer or enrollment API is implemented by this document or by the current signaling registry foundation.

The existing Flutter application authenticates warehouse users locally in SQLite. That local login is not a WAN identity provider and must not be reused as a signaling-server credential.

## Trust boundaries

- The signaling service accepts only short-lived access tokens issued by a trusted NaeemSoft device-authentication service.
- The issuer proves that a device was enrolled and approved by the primary device for its tenant and warehouse.
- The signaling service independently checks that the token subject maps to an active, approved row in its PostgreSQL device registry.
- Caller-supplied tenant, warehouse, or device identifiers are never authoritative.
- The signaling service never accepts warehouse transactions, backups, SQLite files, passwords, or user session cookies.

## Access-token requirements

The issuer must sign short-lived tokens with an asymmetric algorithm and publish rotating public keys through a trusted JWKS endpoint. The verifier must pin the expected issuer and audience in deployment configuration and reject algorithm confusion, unsigned tokens, unknown key IDs, expired tokens, not-yet-valid tokens, and revoked token IDs.

Required claims:

| Claim | Meaning |
|---|---|
| iss | Exact configured NaeemSoft issuer |
| aud | Exact signaling service audience |
| sub | Stable enrolled-device subject |
| tenant_id | Tenant UUID |
| warehouse_id | Warehouse UUID |
| device_id | Enrolled device identifier |
| scope | Explicit signaling permission |
| iat / nbf / exp | Token validity window |
| jti | Unique token identifier for revocation/replay controls |

The issuer must not place passwords, private keys, warehouse data, or reusable TURN shared secrets in the token. Tokens should have a short lifetime (target no more than 5 minutes) and be refreshed only after device re-authentication.

## Device proof and enrollment

1. The joining device creates or loads its Ed25519 key pair using the existing Flutter DeviceIdentity primitive.
2. The primary device presents a one-time enrollment invitation bound to tenant, warehouse, primary device, expiry, and a random nonce.
3. The joining device sends its public key and proves possession by signing a fresh server challenge.
4. The service verifies the challenge signature and binds the public key fingerprint to the enrollment record.
5. The primary explicitly approves the pending device and assigns its role.
6. Only an approved device may obtain a signaling access token.
7. Revocation immediately blocks token refresh and causes existing signaling connections to be closed. Short token lifetime is a backstop, not the only revocation mechanism.

The QR invitation must not contain a long-lived bearer token or private key. The existing local HTTPS QR flow is a separate transport and must be deliberately integrated; do not silently replace its behavior.

## Challenge transcript

The challenge signature must cover a canonical, versioned transcript containing:

- domain separator NaeemSoft-WMS/device-enrollment/v1
- server-generated random challenge (at least 32 bytes)
- tenant UUID and warehouse UUID
- claimed device identifier and public-key fingerprint
- enrollment invitation ID and expiry
- protocol version

The server stores only a cryptographic hash of the challenge, enforces single use, and expires it quickly (target 2 minutes). A challenge cannot be reused across tenants, warehouses, devices, or enrollment attempts.

The current Flutter DeviceIdentity.signChallenge method prepends its own versioned domain separator to the supplied bytes. Integration must define the exact canonical byte encoding and add cross-language test vectors before it is used in production.

## Registry requirements

The PostgreSQL registry stores tenant, warehouse, device public key, fingerprint, role, approval state, timestamps, and revocation state. It does not store warehouse business records.

A token is accepted only when:
- its issuer, audience, signature, validity window, and scope are valid;
- tenant_id, warehouse_id, and device_id match the server-side enrolled device row;
- the device is approved and not revoked or disabled;
- the tenant and warehouse are active;
- the token ID is not revoked.

## Required tests before WSS is enabled

- unknown issuer, wrong audience, wrong algorithm, invalid signature, expired token, future nbf, unknown kid;
- tenant or warehouse claim mismatch;
- device ID spoofing and public-key mismatch;
- pending, disabled, and revoked device;
- replayed or expired enrollment challenge;
- challenge substitution across tenant, warehouse, device, or invitation;
- approval by a non-primary device;
- token refresh after device revocation;
- signing-key rotation and old-key overlap;
- multiple independent tenants with identical local device labels.

## Deployment decision still required

Before production implementation, NaeemSoft must choose and operate the trusted token issuer and its key lifecycle. Do not invent an issuer URL, signing key, OAuth provider, or production secret. Until that service exists, the signaling server must not accept WebSocket clients.
