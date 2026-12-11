# NaeemSoft-WMS Hybrid Central Synchronization Architecture

Status: approved target architecture; implementation plan. This document does not claim that transaction synchronization or remote relay is already implemented.

## 1. Approved operating model

- Hybrid transport: local Wi-Fi/mobile hotspot when devices share a LAN; secure remote transport when they are on different networks.
- Central authority: the designated main Android phone is the authoritative SQLite database and final transaction approver.
- Offline-first clients: each secondary Android phone retains its own SQLite database and durable pending-operation queue.
- No cloud database is authoritative. A relay, if deployed, forwards encrypted/authenticated traffic and may temporarily queue opaque messages, but it must not become the business system of record.

## 2. Existing implementation baseline

The current branch already contains:
- `sync_devices` registration records and pending/approved/revoked states.
- One-time six-digit pairing code, device token generation and token-hash storage.
- Main-phone HTTP listener on port 8787.
- Local IPv4 address discovery and client-side host address configuration.
- Device status checks and administrator approval/revocation UI.

The current code does NOT yet implement:
- Actual invoice, stock movement, payment, return, HR or master-data synchronization.
- Durable transaction outbox/inbox and idempotent central application.
- Remote connectivity across NAT/mobile networks.
- End-to-end encrypted transport. The current local listener uses plain HTTP and must not be exposed directly to the public Internet.
- Conflict resolution, replay protection, recovery cursors or full sync health monitoring.

## 3. Target topology

### Local mode
1. Main phone starts the local gateway on the LAN interface.
2. Secondary phones connect using the main phone's local address.
3. Pairing and transaction exchange occur on the local network.
4. If the LAN becomes unavailable, clients continue recording permitted offline operations locally.

### Remote mode
1. Do not port-forward TCP 8787 from the public Internet to the phone.
2. Use either:
   - a managed private overlay VPN (preferred for the first remote deployment), where the main phone and clients receive private overlay addresses; or
   - a small HTTPS relay/gateway hosted on a VPS. Devices establish outbound TLS connections to the relay, avoiding inbound mobile-network/NAT requirements.
3. Keep the main phone as the authoritative SQLite host. A relay transports authenticated messages only and must not rewrite business transactions.
4. The remote transport endpoint, TLS certificate validation, relay credentials and organization identity must be configurable and stored securely.

## 4. Transaction synchronization model

Use a transactional outbox on every device and an inbox/deduplication ledger on the main phone.

Each operation envelope must contain:
- `operation_id`: globally unique UUID generated once on the originating device.
- `organization_id` and `device_id`.
- `actor_user_id` and role snapshot.
- `entity_type`, `entity_id`, and operation type.
- `payload_schema_version`.
- `created_at_utc` and monotonic per-device sequence number.
- Optional reference to a preceding operation and a payload checksum.

Local write procedure:
1. Validate user permission and business rules available locally.
2. In one SQLite transaction, write the local business record and its outbox envelope.
3. Mark the record as pending synchronization.
4. Return control to the user without waiting for the network.

Central apply procedure:
1. Authenticate the device and confirm it is approved and not revoked.
2. Validate organization, role, operation schema, payload size and sequence.
3. Check the inbox for the operation_id. If already applied, return the original acknowledgement.
4. Apply the business operation inside a single SQLite transaction using existing domain rules.
5. Record the operation_id, device sequence, central result and acknowledgement.
6. Return the acknowledgement; only then may the client mark the outbox item as synchronized.

Never use last-write-wins timestamps for stock, payments, returns, invoices or payroll. These are business transactions, not replaceable documents.

## 5. Central authority and offline policy

- Main phone is the sole authority for final posting of stock and financial transactions.
- Client-created transactions are locally saved as pending until the main phone accepts them.
- Pending client operations must be visibly distinguished from centrally approved balances.
- For stock-sensitive sales/issues, the client may use a cached availability estimate, but must show that final stock acceptance is pending. The central device validates available stock at apply time.
- If a central validation fails, return a structured rejection with reason; retain the local draft and provide a correction/retry workflow.
- Master data changes (products, units, customers, suppliers, permissions) are versioned and distributed from the central device.
- Sensitive HR and financial operations require explicit role/permission validation centrally.

## 6. Ordering, duplicates and conflicts

- Maintain a monotonically increasing sequence per device.
- Preserve order for operations that depend on each other (invoice header/lines/approval, payment allocation, return references).
- Use idempotency keys; retries must never create a second invoice, payment or stock movement.
- Use tombstones for deletions/archiving so offline devices receive removals safely.
- For master-data edits, use entity revision numbers and reject stale edits requiring review.
- Do not silently merge conflicting financial or stock records.
- All approvals, rejections, revocations and manual conflict resolutions are audit logged.

## 7. SQLite schema additions required

Create additive, versioned migrations (do not replace or reset the existing database):
- `sync_outbox`: operation_id, device_id, sequence_no, entity_type, entity_id, payload_json, payload_hash, created_at, retry_count, status, last_error.
- `sync_inbox`: operation_id unique, source_device_id, sequence_no, received_at, applied_at, result_json.
- `sync_cursors`: peer/device id, last acknowledged outbound sequence, last received central sequence.
- `sync_conflicts`: operation_id, entity reference, conflict code, details, resolution status, resolved_by, resolved_at.
- Extend `sync_devices` with protocol version, last successful sync, last error, app/schema version and optional remote peer identifier.
- Index all queue/status/sequence columns used for polling.

Migration rules:
- Run a verified backup before migration.
- Use SQLite transactions for schema and data migration.
- Never delete old tables or reset user data.
- Keep payload schema versions so older clients can be rejected or upgraded safely.

## 8. Security requirements

- Never expose the existing plain-HTTP listener directly to the Internet.
- Remote traffic must use TLS with certificate validation or a private authenticated VPN.
- Pairing code is short-lived and rate-limited; device tokens are high entropy, stored hashed on the main device and in Android secure storage on clients.
- Prefer short-lived session credentials derived after pairing; support token rotation and immediate revocation.
- Bind every request to organization, device and user identity.
- Enforce payload limits, request timeouts, replay protection and rate limits.
- Do not log passwords, tokens, pairing codes or sensitive HR payloads.
- Encrypt exported backups; keep encryption keys separate from backup files.

## 9. Recovery and backup

- Main-phone backup includes the full SQLite database, schema version, organization identifier and sync metadata.
- Back up before app upgrades and schema migrations.
- Restore must validate checksum, organization identity, schema compatibility and database integrity before replacing the live database.
- After restoring a central phone, rotate/reconfirm its host identity and resume clients from durable acknowledged cursors.
- Keep multiple dated backups outside the main phone.

## 10. Device administration and observability

The device screen should show:
- Device label, role, approval state and revocation state.
- Current transport: Local / Remote / Offline.
- Last seen and last successful synchronization.
- Pending outgoing and incoming operation counts.
- Last error and retry action.
- Main phone identity and organization identity.
- Pair, approve, change role, revoke, rotate credentials and re-pair actions.

## 11. Delivery phases

### Phase A — Local transaction synchronization
- Add outbox/inbox/cursor/conflict schema.
- Define typed operation envelopes and idempotent apply handlers.
- Add sync transport endpoints to the local gateway.
- Implement initial master-data pull and transaction push/pull.
- Test three Android phones on hotspot with airplane-mode interruption and duplicate retries.

### Phase B — Remote transport
- Select and provision either private VPN or HTTPS relay.
- Add secure endpoint configuration and remote connection health checks.
- Verify remote pairing and sync across different mobile/Wi-Fi networks.
- Do not enable remote mode until TLS/VPN identity and authorization tests pass.

### Phase C — Production hardening
- Automated backup before migrations and releases.
- Large dataset paging, resumable transfers, compression and checksums.
- Conflict review UI, audit trail and operational diagnostics.
- Test phone replacement, restore, revoked devices, clock drift, duplicate packets and partial failures.

## 12. Acceptance criteria

The feature is not production-ready until all of the following pass:
1. Three devices can pair and administrator approval is enforced.
2. Local hotspot sync works with Internet disabled.
3. Remote sync works across unrelated networks through the selected secure transport.
4. Each operation is applied at most once, even after repeated retries.
5. No client can finalize central stock or financial balances without central validation.
6. Offline operations survive app restarts and device network changes.
7. Revoked devices cannot submit or receive protected data.
8. Backup/restore preserves records and resumes synchronization without duplicate posting.
9. Existing single-device workflows and all existing SQLite data survive migration.
10. Flutter analysis, tests and release APK build pass.
