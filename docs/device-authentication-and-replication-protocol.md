# Current transport and onboarding implementation status (2026-12-29)

The feature branch now has a TLS-protected device-enrollment transport and a host-first startup gate.

## Implemented in code

- The host accepts device-gateway traffic only through `HttpServer.bindSecure` using an automatically generated local self-signed certificate and matching private key.
- The host creates its TLS identity on first start and stores the certificate/private key in platform secure storage, not in SQLite or warehouse backups. No manual certificate or key import is required. The certificate/key match and local pinned TLS handshake are validated before the host starts.
- The host screen displays the certificate SHA-256 fingerprint. QR invitations use protocol marker `NWM5` and include the HTTPS endpoint, short-lived pairing code, and certificate fingerprint.
- The joining client pins the SHA-256 digest of the exact certificate DER, rejects expired/not-yet-valid certificates, and has no HTTP downgrade or fallback path.
- Client enrollment writes its host/device/session markers to secure storage and does not open or create a local warehouse database.
- On application startup, a device with a saved host marker skips local database opening and the organization setup wizard. It automatically contacts the host over pinned HTTPS before offering the next stage. If the host cannot be reached, it remains blocked and does not fall back to a local database.
- A new host installation explicitly creates its own SQLite warehouse database before organization setup and first-administrator creation. Existing installations with a database continue to use that database as their host/standalone workspace.

## Employee authentication status

Host-side employee authentication and host-issued sessions have now been added to the feature branch:

- `POST /v1/employee-login` accepts credentials only from a device whose pairing token is valid and whose device status is `approved`. It verifies the employee against the host's `users` table using the existing `PasswordSecurity.verify` implementation.
- The host returns only the employee's non-secret identity fields and a cryptographically random 12-hour session token. The host stores only the token hash in `sync_employee_sessions`.
- `GET /v1/employee-session` validates the device token, employee session, expiry, active account state, and password-hash snapshot. Password reset or account deactivation therefore invalidates the session.
- `POST /v1/employee-logout` revokes the matching host session.
- The client service methods `authenticateEmployeeWithHost`, `restoreHostEmployeeSession`, and `logoutEmployeeFromHost` use the pinned HTTPS client. The employee password is not persisted; only the host-issued session token is stored in platform secure storage.
- Existing databases are migrated from schema version 47 to 48 without replacing warehouse data. New databases create the same session table.

The login attempt throttle currently lives in host process memory and resets when the host process restarts. It is a basic abuse limiter, not a persistent lockout policy.

## Still not implemented

- The paired-device startup gate now displays a remote employee sign-in form after device approval, restores an existing host session, and supports host logout. After successful authentication it deliberately remains on the gate and clearly blocks local business screens.
- Existing business screens still use `WmsDatabase.instance.database`. The catalog snapshot and generic replica change/ack routes now require both an approved device bearer token and a valid host employee session (active account, unexpired session, unchanged password hash). Invoice, stock, cashbox, finance, and mutation endpoints/repositories are not implemented for remote clients; those operations must remain blocked.
- The paired-client gate now shows a read-only product catalog after employee sign-in. `fetchRemoteProductCatalog` requests the protected HTTPS snapshot using the device token and employee session, then holds products, units, and aliases in memory only. The screen has search and refresh; it does not import rows into SQLite or open a local warehouse database. The older `syncCatalogFromHost` local-import path remains disabled by `_requireHostBackedBusinessRepositories`.
- Remote invoice, stock, cashbox, and finance repositories/screens; full operational command replication, idempotency, lease/fencing, and safe authority transfer.
- Automated integration tests for the new HTTP authentication endpoints, three-device physical acceptance tests, and Android/Windows host-client cross-platform tests.

Therefore the branch now contains the host authentication and session API, but the joining device is **not yet a production-ready remote WMS client**. Do not enable local `AuthGate`, `FirstRunSetupGate`, or any local business screen on a client. Do not claim live shared operations until remote repositories and authorization checks are complete.

The old `HttpServer.bind` and HTTP QR paths remain in the file history only; the active host start path uses `bindSecure`, automatically provisions the local certificate, and the active QR uses HTTPS plus the certificate fingerprint.

---

# Device Authentication and Replication Protocol


## Status

Design specification only. This document does not claim that secure multi-device replication or automatic authority failover is implemented.

## Current security finding and implementation status (verified against checked-in code, 2026-12-29)

The active host listener is now `HttpServer.bindSecure`. The active NWM5 QR contains an HTTPS endpoint, a short-lived pairing code, and the host certificate SHA-256 fingerprint. The joining client disables system trust roots and accepts only the exact pinned certificate DER fingerprint while checking certificate validity dates. No HTTP fallback or HTTPS-to-HTTP downgrade remains.

This secures device enrollment, device-status checks, and the newly added employee-login/session endpoints over pinned HTTPS. It does not yet provide mutual device-key authentication, employee-session enforcement on business endpoints, remote business repositories, or full live replication. The new authentication API still requires automated integration and physical-device validation before production release.

The Ed25519 identity helper is still not wired into the registration/status routes. Device bearer-token authentication remains the application-level device credential. A checksum detects accidental corruption; it does not provide confidentiality or authenticate the sender. The local secure-storage pairing marker is a startup safety interlock, not a cryptographic proof that a database belongs to the genuine primary device.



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

- The current client disables system trust roots and accepts only the exact SHA-256-pinned leaf certificate after checking its validity window. Host and client SecurityContexts enforce TLS 1.2 as the minimum protocol version. A permissive callback that accepts all certificates is prohibited.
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

The current implementation automatically generates a dedicated self-signed certificate and matching private key inside the host application using an elliptic-curve key pair. The private key is kept in platform secure storage and is never exported or manually imported. The QR invitation transfers only the host endpoint, short-lived pairing code, and certificate fingerprint.

```bash
openssl req -x509 -newkey rsa:3072 -sha256 -nodes -days 365 \\
  -keyout wms-host-key.pem -out wms-host-cert.pem \\
  -subj "/CN=NaeemSoft-WMS"
```

The app displays the SHA-256 fingerprint in the pairing QR. Verify that fingerprint through a trusted channel before scanning/pairing. Do not send the private key to client phones, commit it to Git, or include it in backups. Reissue and re-pair deliberately when rotating the certificate.

## Required implementation and test gates

1. Complete certificate lifecycle with rotation/revocation UX and automated tests for certificate/key mismatch, expiry, rotation, invalid fingerprint, and TLS 1.2 negotiation. Automatic in-app generation, secure-storage persistence, runtime handshake validation, and QR-based client pinning are implemented; CI and physical-device validation remain required.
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
