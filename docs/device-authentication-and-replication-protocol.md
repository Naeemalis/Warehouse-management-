# Device Authentication and Replication Protocol

## Status

Design specification only. This document does not claim that secure multi-device replication or automatic authority failover is implemented.

## Current security finding

The current local gateway in `lib/data/device_sync_service.dart` binds a plain HTTP server and accepts plain HTTP clients. The pairing code, bearer device token, device-status requests, and complete SQLite backup archives are therefore transported without TLS confidentiality or server authentication. A checksum detects accidental corruption; it does not provide confidentiality or authenticate the sender. Do not use this transport for passwords, password verifiers, account changes, or production database archives on an untrusted network.

The existing pairing code and token checks are useful application-level controls, but they do not replace authenticated encryption. The current secondary-device guard based on local secure-storage keys is also not a cryptographic proof that a database belongs to the genuine primary device.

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

- Replace plain HTTP with TLS 1.3. The client must validate the server certificate against the fingerprint established during QR pairing; accepting every certificate through a permissive `badCertificateCallback` is prohibited.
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

## Required implementation and test gates

1. Implement certificate/key lifecycle and QR fingerprint verification.
2. Add authenticated encrypted transport and negative tests for invalid certificates, invalid signatures, replay, revoked keys, and oversized messages.
3. Bind primary-admin authority to the primary device key and remove reliance on the local pairing-key heuristic as the security boundary.
4. Add the signed account-change journal and acknowledgements; prove that failover devices cannot issue account-management commands.
5. Add operation IDs, idempotency receipts, ordered replication, and atomic document/stock transactions.
6. Implement lease expiry, quorum policy, monotonic terms, fencing, and safe primary-return reconciliation.
7. Replace the password hash with a proper KDF and migrate existing credentials without locking out legitimate users.
8. Test on three physical Android devices, including network partition, simultaneous reconnect, clock skew, duplicate delivery, device loss, revocation, and power loss during a transaction.
9. Only after all gates pass, enable production replication and automatic failover.

## Release rule

A green static-analysis/test workflow or a successful APK build does not prove that distributed authority, secure transport, or multi-device consistency is safe. Those claims require protocol-level and physical-device tests.
