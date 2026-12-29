# Current transport enforcement status (2026-12-29)

The application code now fails closed while the secure transport is unfinished:

- `DeviceSyncService.startHost()` refuses to start the current `HttpServer` listener. The cleartext pairing endpoint is not exposed.
- `registerWithHost()` rejects cleartext HTTP and stops before transmitting a pairing code or device details.
- Client synchronization methods reject saved HTTP endpoints. HTTPS endpoints are also blocked until a real TLS server, certificate provisioning, and certificate/fingerprint verification are implemented.
- The previous HTTPS-to-HTTP downgrade migration has been removed. Existing saved HTTP endpoints are not silently rewritten or used.
- A device with a saved `wms_sync_host` marker is treated as a paired client during startup. Its legacy local warehouse database is not opened, migrated, or backed up as an authoritative database; the file is preserved.
- This is a safety interlock, not a completed TLS implementation. Pairing, remote employee authentication, remote business data access, and live synchronization remain unavailable until the transport and end-to-end protocol gates below pass.

Do not remove these guards merely to restore pairing. Replace them only with an implemented and tested authenticated TLS transport and a verified host identity bootstrap.

---

# Device Authentication and Replication Protocol

## Status

Design specification only. This document does not claim that secure multi-device replication or automatic authority failover is implemented.

## Current security finding and implementation status (verified against checked-in code, 2026-12-29)

**The checked-in implementation currently uses plain HTTP and is not safe for employee credentials or production remote sessions.** In `lib/data/device_sync_service.dart`, the host calls `HttpServer.bind`, the client accepts only `http://` URLs on port 8787, and the QR builder in `lib/device_sync_screen.dart` emits an `NWM4` payload containing an HTTP URL. Pairing sends the pairing code and receives a reusable device bearer token over that unencrypted connection. The code shown in this branch does not call `HttpServer.bindSecure`, does not pin a TLS certificate, and does not fail closed on missing TLS material.

Consequently:
- Do not transmit employee usernames/passwords or issue remote employee sessions over the current gateway.
- Do not describe the current pairing as encrypted or certificate-pinned.
- Existing device bearer tokens sent over HTTP can be observed or stolen by an attacker on the network. Re-pairing alone does not solve this.
- The Ed25519 identity helper described below is not wired into the current registration/status routes.
- The earlier NWM3/TLS implementation claim in this document was inaccurate for the current checked-in branch and is superseded by this verified finding.

Before remote employee login or business commands are enabled, implement and test an authenticated encrypted transport (for example, TLS with a verifiable pinned host identity), secure enrollment, challenge-based device authentication, session issuance/revocation, and replay protection. No permissive certificate callback or HTTP fallback is allowed.

A checksum detects accidental corruption; it does not provide confidentiality or authenticate the sender. The current secondary-device guard based on local secure-storage keys is also not a cryptographic proof that a database belongs to the genuine primary device.



## Device identity primitive implementation status (2026-12-19)

The branch now contains an Ed25519 device-identity primitive in `lib/data/device_identity.dart`. On first use it creates a key pair, stores the private and public key material in Flutter secure storage, derives a stable device identifier from the public-key SHA-256 fingerprint, and signs domain-separated server challenges. The verification helper rejects malformed challenge lengths, public keys, and signatures. Unit tests cover valid signatures, challenge substitution, and malformed inputs.

This is a cryptographic building block only. It is **not yet wired into** the NWM3 QR enrollment, `/v1/register`, `/v1/device-status`, or backup requests. Existing bearer-token device authentication therefore remains the active protocol. Do not claim device-key authenticated pairing or request authentication until the server issues single-use random challenges, verifies signatures against approved public keys, records nonce consumption, and rejects revoked keys. The first-use key creation and Android secure-storage behavior also require physical-device validation before production use.

## Security objectives

1. One cryptographically identified primary administrator controls account creation, edits, deletion, activation, and password resets.
2. Operational authority and account-administration authority are separate capabilities. A failover device never inherits primary-administrator authority.
3. All device-to-device traffic has confidentiality, integrity, peer authentication, replay protection, and bounded message sizes.
4. Account changes and warehouse operations are append-only, uniquely identified, idempotent, acknowledged, and auditable.
5. A single writer is fenced at all times. A stale or partitioned device cannot continue committing warehouse mutations after losing its authority lease.
6. A restored or copied SQLite database cannot manufacture a trusted device identity.

## Proposed enrollment and device identity

- Generate a distinct asymmetric device key pair during first-run enrollment. Keep the private key in Android Keystore-backed storage where supported; never export it in a QR code or database backup.
- The primary device has a separately marked primary identity. Its public-key fingerprint is the trust anchor for the warehouse.
- Pairing QR data contains the warehouse ID, primary device ID, endpoint candidates, protocol version, one-time enrollment nonce, expiry, and the primary TLS certificate/public-key fingerprint. It contains no reusable password or long-lived bearer secret.
- The joining device verifies the displayed fingerprint through the QR scan, creates its own key pair, and proves possession of its private key during enrollment.
- The primary explicitly approves the new public key and assigns a device role. The resulting device record is bound to that public key, not merely a caller-supplied device ID.
- Revocation is recorded by the primary and propagated as a signed event. A revoked key cannot re-enroll itself using an old QR or token.

## Transport and request protection

- Replace plain HTTP with authenticated TLS. The current client disables system trust roots and accepts only the exact SHA-256-pinned leaf certificate after checking its validity window; a permissive callback that accepts all certificates is prohibited. The current code does not yet enforce a specific TLS protocol-version floor.
- Authenticate each client with its enrolled device identity (mutual TLS or a reviewed challenge-signature protocol).
- Bind each request to the HTTP method, normalized path, device ID, authority term, request ID, timestamp, nonce, and body digest.
- Reject reused nonces/request IDs, stale timestamps outside a narrowly defined clock-skew window, mismatched body digests, unknown keys, revoked devices, and stale authority terms.
- Use idempotency keys for all mutating commands. Store the accepted command ID and result in the same SQLite transaction as the business mutation.
- Stream large backups only over the authenticated encrypted channel. Keep integrity checks, SQLite quick_check, size limits, atomic temporary-file replacement, and backup retention. A checksum alone is not an authentication mechanism.

## Primary administrator and account-change journal

- Store the primary administrator identity as a public-key-bound trust record, not as a freely editable Boolean flag alone.
- Keep the current primary account-management rule: only the primary administrator may create, edit, delete, activate/deactivate accounts, or reset passwords.
- Store passwords using Argon2id where a maintained implementation is available, or PBKDF2-HMAC-SHA-256 with a high calibrated work factor and unique random salt. A single SHA-256 operation is not an acceptable password KDF.
- Never transmit plaintext passwords. Transmit a password-change event only inside the authenticated encrypted channel; use a modern password verifier and ensure it is never exposed in logs or backups shared outside trusted enrolled devices.
- Add an append-only `account_change_log` with event UUID, sequence, entity ID, action, non-secret metadata, actor identity, authority term, timestamp, payload digest, and primary-device signature.
- Each enrolled device tracks the last applied sequence and acknowledges event IDs. Duplicate events are harmless. Gaps block dependent account operations until repaired.
- Password reset, disable, and delete events revoke affected sessions on every device. The primary remains non-deletable and non-disableable.

## Warehouse transaction replication

- Extend the existing operation journal with globally unique operation IDs, device ID, authority term, sequence, payload digest, and idempotency receipt.
- A document header, lines, stock movements, FIFO allocations, and the operation receipt must commit in one SQLite transaction.
- Replication is ordered. Devices acknowledge contiguous sequence ranges; missing events are requested explicitly. Never infer success from a network send.
- Conflict resolution must not silently add or subtract stock. Conflicting warehouse mutations are quarantined for primary review; immutable source events remain available for audit.
- Backups remain recovery artifacts and must never be merged into the live database automatically.

## Authority lease and failover

- Model the primary device identity separately from the current operational writer.
- Every write carries a monotonically increasing authority term and a fencing token issued under the agreed election protocol.
- A device may write only while holding a valid lease for the current term. On lease expiry, it becomes read-only before another device is permitted to write.
- A returning primary must not immediately resume writes. It first obtains the current journal, reconciles all acknowledged and pending operations, advances the authority term, and fences the former writer.
- With intermittent connectivity, a partitioned former primary may still believe it is active. Therefore automatic failover without a quorum/lease protocol and enforceable fencing is unsafe. Until this protocol is implemented and tested, failover must not be advertised as safe and the system must prefer read-only mode over concurrent writers.

## TLS certificate provisioning

Generate a dedicated self-signed certificate and private key on a trusted administrative workstation or device with OpenSSL. Keep the private key secret and import both PEM blocks only into the primary phone's TLS setup panel. Example for a one-year local-LAN certificate:

```bash
openssl req -x509 -newkey rsa:3072 -sha256 -nodes -days 365 \\
  -keyout wms-host-key.pem -out wms-host-cert.pem \\
  -subj "/CN=NaeemSoft-WMS"
```

The app displays the SHA-256 fingerprint in the pairing QR. Verify that fingerprint through a trusted channel before scanning/pairing. Do not send the private key to client phones, commit it to Git, or include it in backups. Reissue and re-pair deliberately when rotating the certificate.

## Required implementation and test gates

1. Add a safe in-app certificate-generation/import lifecycle and test certificate/key mismatch, expiry, rotation, and invalid fingerprint rejection.
2. Add device-key authentication (mutual TLS or reviewed challenge-signature protocol), request nonces, replay protection, revoked-key enforcement, and negative tests for invalid certificates, invalid signatures, replay, revoked keys, and oversized messages.
3. Bind primary-admin authority to the primary device key and remove reliance on the local pairing-key heuristic as the security boundary.
4. Add the signed account-change journal and acknowledgements; prove that failover devices cannot issue account-management commands.
5. Add operation IDs, idempotency receipts, ordered replication, and atomic document/stock transactions.
6. Implement lease expiry, quorum policy, monotonic terms, fencing, and safe primary-return reconciliation.
7. Replace the password hash with a proper KDF and migrate existing credentials without locking out legitimate users.
8. Test on three physical Android devices, including network partition, simultaneous reconnect, clock skew, duplicate delivery, device loss, revocation, and power loss during a transaction.
9. Only after all gates pass, enable production replication and automatic failover.

## Release rule

A green static-analysis/test workflow or a successful APK build does not prove that distributed authority, secure transport, or multi-device consistency is safe. Those claims require protocol-level and physical-device tests.
