# Offline Transaction Synchronization: Verified Implementation State

Branch: `feature/android-windows-transaction-sync-v1`
Repository: `Naeemalis/Warehouse-management-`

## Verified facts

- The app uses a local SQLite database on Android and Windows.
- `SyncTransactionEnvelope` and `SyncTransactionOutbox` provide an envelope and durable outbox API.
- `DocumentTransactionSnapshotBuilder` builds a portable document aggregate containing document lines, expiry splits, stock movements, FIFO allocations, and approval history.
- The local SQLite repository also captures document lifecycle operations atomically: receipt/issue/sale draft creation, return draft creation, submission, rejection, and approval. The capture helper builds the aggregate and enqueues it inside the same business transaction. Approval capture occurs after stock/FIFO posting. The connected-device remote-draft handler has a separate atomic capture path.
- `createRemoteDocumentDraft` sends a draft to the host. It is a separate remote workflow; local repository draft creation is also captured to the outbox.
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

### Phase A — local capture (partially implemented)

- Implemented atomic document aggregate capture for receipt/issue/sale draft creation, return drafts, submission, rejection, and approval.
- The aggregate includes document header, lines, expiry splits, stock movements, FIFO allocations, and approval history. Stable UIDs/business keys replace local integer foreign keys in the exported payload.
- Added tests for aggregate identity export and stable identity reuse.
- Added outbox tests for atomic rollback, local sequence ordering, pending retrieval, and one-time acceptance state changes.
- Still missing: delivery/cancellation, customer/supplier payments, cashbox movements, accounting journals, stocktake/opening-stock, and other module operations. Existing local document capture is not yet evidence of end-to-end synchronization.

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


## Latest verification update

- Local document lifecycle capture was confirmed by reviewing the actual repository diff in `lib/data/wms_database.dart`; the earlier statement that only the host remote-draft path was captured was incomplete and has been corrected here.
- Added `test/data/sync_transaction_outbox_test.dart` to exercise atomic business-write/outbox rollback, per-device sequence progression, pending retrieval, and one-time acceptance.
- Latest commit: `0b97ab297927d21537c26b4162ffb490d3caaac4`.
- Android and Windows GitHub Actions runs were created for both push and pull-request events, but were still queued at the last check. No passing result or release artifact is claimed.
