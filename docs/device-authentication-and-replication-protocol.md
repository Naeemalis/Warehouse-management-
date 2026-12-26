# Device Authentication and Replication Protocol

## Status

Design specification only. This document does not claim that secure multi-device replication or automatic authority failover is implemented.

## Current security finding and implementation status

The previous implementation used plain HTTP. The current branch automatically provisions a self-signed PEM X.509 certificate and matching private key on the primary phone when the host starts, and fails closed if the stored identity is incomplete or invalid. The host binds with `HttpServer.bindSecure`; client pairing, status checks, and backup uploads require HTTPS and a SHA-256 certificate fingerprint carried in the `NWM3` QR payload. The client disables system trust roots and accepts only the exact pinned leaf certificate. The certificate and private key are stored in platform secure storage. Legacy `NWM1`/`NWM2` HTTP pairing payloads are rejected by the updated screen.

This is a transport-hardening milestone, not a complete distributed trust system. The client still authenticates with a bearer device token inside the pinned TLS channel; mutual TLS/device-key signatures, request nonces, replay prevention, signed account events, and writer fencing are not implemented. Certificate rotation requires a deliberate re-pair with a newly verified fingerprint. The host now generates a self-signed RSA-2048 TLS certificate and matching private key on first start when neither is present, validates the pair, and stores both in platform secure storage. The client trusts only the SHA-256 leaf-certificate fingerprint carried in the QR payload. The private key is never included in QR data or sent to client devices. If only one half of the identity remains in storage, startup fails closed instead of silently rotating the identity.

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

The app generates a dedicated self-signed certificate and private key on the primary phone at first host start. Manual PEM entry is not required. Keep the private key on the primary phone; only the certificate fingerprint is distributed in the QR payload. For emergency/manual provisioning, a certificate may still be generated outside the app using OpenSSL:

```bash
openssl req -x509 -newkey rsa:3072 -sha256 -nodes -days 365 \\
  -keyout wms-host-key.pem -out wms-host-cert.pem \\
  -subj "/CN=NaeemSoft-WMS"
```

The app displays the SHA-256 fingerprint in the pairing QR. Verify that fingerprint through a trusted channel before scanning/pairing. Do not send the private key to client phones, commit it to Git, or include it in backups. Reissue and re-pair deliberately when rotating the certificate.

## Required implementation and test gates

1. Add certificate renewal/rotation controls and test certificate/key mismatch, expiry, rotation, and invalid fingerprint rejection. The initial automatic generation and secure storage are implemented; existing clients must deliberately re-pair after certificate rotation because their pinned fingerprint will change.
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
