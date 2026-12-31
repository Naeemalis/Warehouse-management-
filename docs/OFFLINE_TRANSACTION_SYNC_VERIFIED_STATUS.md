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
- `transaction_sync_schema.dart` creates inbox/outbox/identity/cursor/conflict tables.
- Added authenticated `POST /v1/transactions/push` on the existing TLS listener at port 8787. It validates the approved device token, active host employee session, origin-device match, actor username, schema version, and an explicit operation-type allowlist.
- The host durably stores a received envelope in `sync_transaction_inbox` with a payload hash. Duplicate delivery with the same UID and hash is idempotent; reusing a UID with different content returns a conflict.
- Added a host/peer business applier for `payment.customer_recorded` and `payment.supplier_recorded`. It resolves the party by stable `sync_uid`, validates the active actor, inserts the payment and stable payment identity, relies on the existing cashbox trigger for cash methods only, and marks the inbox row accepted with the host-assigned central sequence in the same SQLite transaction. Missing parties remain received and are not posted.
- Added host/peer application for `document.approved`. It requires the corresponding draft and all product, unit, user, stock-location, line, and FIFO-batch dependencies. It recreates stock movements, receipt batches, FIFO allocations, and approval history with stable UID mappings in one SQLite transaction; it validates movement coverage, movement/line quantities, batch product relationships, and batch remaining/returnable quantities before acceptance. Missing dependencies or invalid allocations roll back the full apply.
- Added host and peer application for `document.draft_created`: it resolves supplier/customer, creator, stock location, product, unit, and referenced document-line dependencies by stable identities, then inserts the draft header, lines, and expiry splits with identity mappings in the same transaction. Missing product/unit/reference dependencies throw and roll back the entire draft, leaving the inbox row `received`. Draft application does not post stock movements.
- The sender marks its local outbox row accepted only when the host returns `applied: true` and a central sequence. Unsupported lifecycle events remain received/in-flight; they are not treated as successful business application.
- Added `GET /v1/transactions/changes` and `POST /v1/transactions/ack` with authenticated per-device cursors. The client pull path applies accepted customer/supplier payment, document-draft, and document-approval envelopes locally and acknowledges only after the local transaction commits. Origin-device echoes are recorded as already committed rather than replaying the same operation. Missing document/FIFO dependencies keep the cursor unacknowledged.
- The host publishes its own locally recorded customer/supplier payments and supported document draft/approval operations into the central feed without replaying their already-committed local business effects.
- Added client `pushPendingTransactionsToHost`, `syncAcceptedTransactionsFromHost`, and `synchronizeTransactionsNow` service methods, plus outbox in-flight attempt tracking. Lost responses are retryable. A host HTTP 202 can mean `received` or `accepted`: only an `accepted` response with `applied: true` and a central sequence marks the local outbox accepted. Unapplied document envelopes remain in-flight.
- Important: customer/supplier payment operations, document draft creation, and document approval now have host/peer business application paths. Approval application recreates stock movements, receipt batches, FIFO allocations, and approval history atomically using stable identities; it checks referenced batches and available quantities before posting. Rejection, submission, delivery, cancellation, reversal, independent cashbox movements, expenses, payroll, accounting journals, stocktake, and opening-stock operations still do not have complete peer business appliers. The device connection screen's existing sync button is wired to `synchronizeTransactionsNow()` and reports accepted/waiting/conflict/applied/blocked counts. This is a user-triggered sync pass only; no automatic lifecycle/background scheduler has been added.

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
- The aggregate includes document header, lines, expiry splits, stock movements, FIFO allocations, and approval history. Stable UIDs/business keys replace local integer foreign keys in the exported payload. Host/peer application now covers drafts, submission, rejection, approval with stock/FIFO posting, delivery, stock reversal, and cancellation; remaining finance and inventory modules are still pending.
- Added tests for aggregate identity export and stable identity reuse.
- Added outbox tests for atomic rollback, local sequence ordering, pending retrieval, and one-time acceptance state changes.
- Added after the original audit: customer and supplier payment capture. Each payment now receives a stable synchronization identity and a portable payload containing the party UID, amount, payment date/method, reference, notes, and actor. The outbox insert occurs in the same SQLite transaction as the payment and audit row. Cash payments continue to generate their cashbox row through the existing SQLite trigger on the receiving database; this has not yet been verified end-to-end.
- Added delivery confirmation capture: the delivered document aggregate is enqueued atomically with the delivery status update.
- Added cancellation capture: the stock-reversal document and the cancelled source document are both enqueued in the same transaction that records the reversal and cancellation.
- Still missing: independent cashbox movements/operating expenses, payroll and other HR financial events, accounting journals/opening balances, stocktake/opening-stock workflows, and other module operations. These local captures do not automatically implement host acceptance or peer application. The current document appliers cover draft creation, submission, rejection, approval, delivery, stock reversal, and cancellation. Other transaction types remain unavailable until their codecs and appliers exist.

### Phase B — host acceptance

- Implemented authenticated HTTPS envelope receipt on the existing fixed port 8787. Durable receipt is distinct from application.
- Implemented host application for customer/supplier payments, including atomic cashbox trigger effects and central sequence assignment.
- Implemented host/peer application for portable document drafts, submission, rejection, approval with stock/FIFO posting, delivery, stock reversal, and cancellation.
- Still required: remaining finance/HR/inventory operations, broader master-data dependency delivery, and UI/lifecycle integration for automatic synchronization.
- Authenticate the enrolled device and host employee session.
- Validate envelope schema, origin identity, transaction UID, sequence, payload hash, actor identity, and supported operation type.
- Store the incoming envelope idempotently in the host inbox.
- Implement a business-operation applier. An inbox row is only "received" until all business effects are applied successfully in one database transaction.
- Return a stable receipt and central sequence only after durable application.

### Phase C — peer distribution

- Implemented accepted-payment feed retrieval and authenticated per-device acknowledgement on port 8787.
- Implemented client pull/apply for customer/supplier payments and supported document lifecycle operations, including stock/FIFO posting and cancellation reversal, with host-assigned sequence preservation and retry-safe cursor advancement.
- Still required: document envelope application, broader master-data dependency replication, and distribution/application for all other business operations.
- Acknowledge only after successful local application; preserve conflicts for explicit resolution.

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
- Latest verified code commits in this continuation: `40b8502c29eb145c0de80eeb13061b607360d1c3` (customer/supplier payment capture), `cdc347193e94cef693fd38688fa5c6262947bd76` (delivery capture), and `6b7baf36dbf9c90fffd78d14441f811df751744b` (cancellation and reversal capture).
- Added durable host inbox receipt, retryable in-flight outbox tracking, and tests for idempotent duplicate receipt, payload substitution conflict, and the distinction between received and applied.
- Added host/peer customer/supplier payment application and tests for cashbox exactly-once behavior, non-cash behavior, duplicate application, missing-party dependency handling, and host-sequence preservation.
- Latest transport implementation commit: `aacbe2a90b16aa6ef5a45614db672a77c7c2516e` (preceded by inbox/outbox support `3bc60d081075e210dc2cd3a21a2290bca3eefc07` and tests `67b99392e5ee523221756030bf363a1e2ab1cf37`).
- Latest host payment applier commit: `56fe8b342935403a4fb73206bea4b71b82c7d214`; service integration commit: `5fe3fd88f3bfe5a68eb1e50d4cc0f491dcf69979`; applier tests: `a70aaf81f1c5e5fe6ddc94dee1e328cbe5220a59` and `cef645252d489f6cdc0e546c8f239d4536cec557`.
- Latest document-draft application commits: `2b635299b753c8ec4be1b426a311745b825fae82` (draft applier), `409a9e40d67690dbf923262c658a2022067f0ff0` (host/peer dispatch), `ed2d8279e7ea9e8c653e0daa4bdb64a881b5d12e` and `f209a50e89f3968d19dfff8d066b1c6c29a608c5` (dependency rollback and cursor safety), `4e1e215b949f5b2f5568dda1d328d8c47db23cc1` (draft application tests). CI is queued; these tests are not yet confirmed passing.
- Approved document stock/FIFO replication commits: `ee222cdc866ab7b19106a07f3e243ede76dff553` (atomic approval applier), `046113df7ea4c422e1e733180e30ae6e9a108164` (host/peer dispatch), `c1d965bab0a551ca96989607c5cab32b31f1106a` (receipt approval and FIFO batch test), `ab700690f74512ade14c13e7246a7851d1dfe730` (host-local draft/approval publication), `e4a5d5bf2e879d54ffdca814b4da423dd750dede` (portable batch location), and `86392ec8d28832cb4193f566214001fbbf8eb4b1` / `439da16e37240525c714aea66394892521bc7349` (movement coverage and quantity validation). These are code/test additions, not yet confirmed by a completed CI run.
- Additional document lifecycle commits: `d682509c0defe033378e65c6801d03e3c33a7dc9` (submission/rejection/delivery applier), `058fdd7ccb8b395a89886b3e70b1b0628f7355bc` (submission/rejection tests), `935edb3baf07d0f178663c324d38a565229c2564` (stock reversal creation and cancellation ordering), `945c028cd28467c2fbfa649325970a1dcc568d53` (service dispatch and host-local publication), and `73121b8245e44b1c5aff47e4f1974c90e302d6c2` (reversal FIFO capacity validation). CI for the current head is queued; no test/build result is yet verified.
- Latest service orchestration commit: `d21cf56690511a88721fe6d4041b008ddda0fa73`; latest outbox ordering fix: `27efb22e362e8aff3724cec667be70ab32993d3f`; latest stable payment identity/applier repair: `3acbdf7eb26cac9e5a46958165ff5e6ef0e66a2f`; payment test fixture updates: `41d6d24c67da39ebf80ecdc0faa9416de0087f9b` and `19398e46978ef30479f7c9d40fff1ebcd9415762`.
- Wired the device connection screen's manual sync button to `synchronizeTransactionsNow()` and changed its result text to report accepted, waiting, conflict, applied, and blocked counts without claiming full warehouse synchronization. UI commits: `9411fe674aa106e2188a8be86088cb51a901fdf2` and `6edbe1f6ff4d98e80afd8fed4d92ae5f64016492`.
- The latest UI commit has no reported GitHub Actions run or commit status yet. Earlier Android/Windows jobs (`53031986317`, `53031986326`) remain queued; no green build is verified.
- GitHub Actions for the latest head were created for Android and Windows on both push and pull-request events: `53031932189`, `53031932270`, `53031942270`, `53031942371`. All four were still `queued` at the last check. No passing CI result, APK, or Windows build artifact is claimed.
