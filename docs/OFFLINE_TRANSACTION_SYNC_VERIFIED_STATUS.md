# Offline Transaction Synchronization: Verified Implementation State

Branch: `feature/android-windows-transaction-sync-v1`
Repository: `Naeemalis/Warehouse-management-`

## Verified facts

- The app uses a local SQLite database on Android and Windows.
- `SyncTransactionEnvelope` and `SyncTransactionOutbox` provide an envelope and durable outbox API.
- `DocumentTransactionSnapshotBuilder` builds a portable document aggregate containing document lines, expiry splits, stock movements, FIFO allocations, and approval history.
- In the current code, the outbox enqueue call at the end of `_remoteDocumentDraft` is inside the host-side handler for `POST /v1/documents/drafts`. This proves capture for that host-side remote draft path only. It does not prove that ordinary offline local receipt, issue, and sale repository workflows enqueue operations.
- `createRemoteDocumentDraft` sends a draft to the host. It is not an offline local-draft implementation.
- `syncReplicaFromHost` and `acknowledgeReplicaChanges` both call `_requireHostBackedBusinessRepositories`, which currently throws. The client replica pull is therefore deliberately disabled.
- The host exposes `GET /v1/replica/changes` and `POST /v1/replica/ack`. These endpoints are not a transaction-envelope push/apply protocol.
- `transaction_sync_schema.dart` creates inbox/outbox/identity/cursor/conflict tables, but schema presence alone does not implement transaction acceptance or business application.

## Non-negotiable safety constraints

1. Do not copy raw SQLite rows between devices. Local integer primary keys are not portable.
2. Do not acknowledge an outbox transaction until the host has durably accepted it and the receiving side can recover its result idempotently.
3. Do not call an inbox record "accepted" merely because its JSON was received. Distinguish received, validated, applied, and published states.
4. Do not publish a document aggregate before all referenced products, units, parties, locations, referenced documents, batches, and users can be resolved by stable identities or explicit business keys.
5. Do not apply stock movements twice. Preserve original movement and FIFO allocation identities and enforce transaction UID idempotency.
6. Do not claim real-time prevention of overselling while devices are disconnected. Define an explicit conflict policy for concurrent offline stock consumption.
7. Keep the existing database and business screens. Schema changes must be additive and migrated; never replace a user's database.

## Required implementation sequence

### Phase A — local capture (not yet verified complete)

- Identify every local business write entry point for draft creation, submission, approval, rejection, returns, stock movements, FIFO allocations, customer/supplier payments, cashbox movements, and accounting postings.
- Add transaction-envelope capture inside the same SQLite transaction as each business operation.
- Use stable entity identities for every referenced record; do not export device-local user IDs.
- Add tests proving rollback removes both the business write and outbox event, and that retries do not create duplicate events.

### Phase B — host acceptance

- Add an authenticated HTTPS push endpoint on the existing fixed port 8787.
- Authenticate the enrolled device and host employee session.
- Validate envelope schema, origin identity, transaction UID, sequence, payload hash, actor identity, and supported operation type.
- Store the incoming envelope idempotently in the host inbox.
- Implement a business-operation applier. An inbox row is only "received" until all business effects are applied successfully in one database transaction.
- Return a stable receipt and central sequence only after durable application.

### Phase C — peer distribution

- Publish accepted operations in an append-only central feed.
- Pull operations using a per-device cursor.
- Apply each operation transactionally using stable UID-to-local-ID mappings and foreign-key dependency ordering.
- Acknowledge only after successful application; preserve conflicts for explicit resolution.

### Phase D — validation

- Unit and SQLite integration tests for duplicate delivery, lost response/retry, interrupted transactions, missing dependencies, conflicting identities, and FIFO integrity.
- Two-device and three-device tests on Android and Windows.
- Verify cashbox, receivables/payables, stock balances, audit identity, and document history after synchronization.
- Verify LAN, Wi-Fi, and hotspot connectivity using HTTPS pinning on port 8787.
- Produce APK and Windows build artifacts only after CI passes.

## Release gate

The feature must remain disabled for general use until Phases A–D are implemented and tested. A green pairing screen, a populated outbox table, or a successful HTTP response is not proof of complete warehouse synchronization.
