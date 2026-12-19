# Shared Warehouse Onboarding and Stock Model

## Decision

NaeemSoft-WMS serves one organization and one warehouse database. Each employee has an individual account and permissions, while all authorized devices operate on the same warehouse records and stock ledger.

The organization profile, invoices, products, suppliers, customers, and stock balances are shared. Users and devices remain separately identifiable.

## First-launch flow

### New main device / first organization

1. Show one account screen with two explicit actions: Create account and Sign in to an existing account.
2. Creating the first account creates the initial organization administrator on the main device.
3. After successful account creation, show the organization setup wizard:
   - application language (Arabic, English, French)
   - country
   - currency and minor-unit precision
   - organization name
   - logo, phone, email, city, area, and address
4. Mark the organization setup complete only after all required settings have been saved successfully.
5. Initialize/verify the main-device role and local database, then open the warehouse workspace.

### Existing account

1. Authenticate the account.
2. Determine whether this device is the registered main device or an additional device.
3. Main device: continue without pairing.
4. Additional device: require an approved pairing with the main device before accessing organization data.
5. Load the authenticated user's permissions and open the same warehouse workspace.

The login form is shared. Device pairing is a background prerequisite/state, not a separate employee login identity.

## Shared warehouse invariants

- One organization, one warehouse, one authoritative live database on the main device.
- Do not create a separate warehouse or stock balance per employee or per device.
- Each employee has an individual account; every transaction must identify its actor and originating device.
- Receipt, sale/issue, return, and approved adjustment documents affect the same stock ledger.
- Draft and pending-approval documents do not change stock.
- Posting a document and writing its stock movements must remain one SQLite transaction on the authoritative database.
- Posting must be idempotent: retrying the same document must not post its stock movements twice.
- Concurrent operations must be serialized by the authoritative host or rejected/retried safely; devices must not independently commit conflicting stock balances.
- Reports must be able to filter by employee, document type, and period without splitting the warehouse ledger.

## Device synchronization boundary

The current device synchronization implementation supports pairing registration/status and transfer of verified backup archives. A backup archive is not a live shared database and must never be automatically merged into the authoritative database.

Before claiming live shared-stock operation, implement and test a transaction-oriented host API or an equivalent single-writer replication protocol. It must include:
- stable globally unique operation/document IDs;
- authenticated device identity and user identity;
- server-side permission validation;
- atomic document + ledger posting;
- duplicate/replay protection;
- conflict handling and ordered acknowledgements;
- incremental pull of authoritative changes;
- recovery after network interruption;
- revocation and re-authorization of paired devices.

QR pairing should provision a device credential and host endpoint only. It must not silently copy a database snapshot and treat it as synchronized live state.

## Database compatibility

Do not change the existing product, document, document-line, stock-movement, or batch schema as part of the onboarding screen reorder. First inspect the current actor/device audit fields and migration history. Add a migration only if a verified missing field is required; never rewrite historical invoice or stock movement records.

## Acceptance tests

1. Fresh main device: account creation is shown before organization setup.
2. After first account creation, the organization setup wizard appears.
3. Existing configured main device: sign-in opens the warehouse without showing setup again.
4. Additional unpaired device: the same sign-in experience is shown, but organization access is blocked until pairing and approval.
5. Paired device: employee sign-in resolves the employee account against the authoritative organization, not by creating a second organization administrator.
6. Two employees' approved receipts and issues affect one authoritative stock balance.
7. Pending documents do not affect stock.
8. Replaying an approved document does not double-post stock.
9. Reports attribute every document to the correct employee and device.
10. A disconnected device cannot claim a transaction was committed to the shared warehouse until the host acknowledges it.

## Implementation progress

- The account gate now wraps the organization setup gate, so first-account creation/sign-in precedes the organization wizard.
- Database schema version 34 initializes the transaction-sync protocol and automatic-authority failover foundation tables on both fresh installs and upgrades (standby priority, lease/fencing epoch, and election claims).
- Added device-scoped remote-session storage (token hashes only) and idempotency receipt storage. These are protocol foundations, not a completed network API.
- Android CI is configured to run on this feature branch.

## Remaining implementation gap

The current device service still transfers verified backup archives; it does not yet provide authenticated employee sessions over a protected transport or a transaction command API. The new receipt table must be written in the same SQLite transaction as each business mutation. The existing HTTP host must not receive employee passwords or claim live shared-stock operation until transport protection, challenge/session authentication, authorization checks, transaction handlers, and client-side integration are implemented and tested.

Do not merge or advertise this branch as live multi-device shared-stock ready yet.

### Command execution foundation (not yet exposed as an API)

- Added `TransactionCommandExecutor` as a host-side SQLite transaction primitive.
- It validates an employee session against the device registration, device approval state, active user, session expiry, and the user's explicit/role permission.
- It checks a device-scoped request UID and payload hash to return the original response for an exact retry and reject UID reuse with different content.
- The supplied business callback receives the same SQLite transaction. A future document handler must perform document creation, stock movements, and audit writes through that transaction; the executor writes the idempotency receipt before the transaction commits.
- Authentication is performed before returning an existing receipt, so a request UID alone cannot be used to retrieve a previous response.

This helper is deliberately not registered as an HTTP route. The existing gateway uses plain HTTP and the pairing token is transmitted without transport encryption. A bearer session token sent over that transport could be intercepted. Do not issue remote employee sessions or expose this executor to network requests until the host/client transport is protected (for example, certificate-pinned TLS or a reviewed authenticated key-exchange protocol), and challenge/session issuance, revocation, and client integration are implemented.

### Remaining work after this foundation

- Secure pairing and protected transport, including key rotation and device revocation behavior.
- Host-issued employee session creation and client sign-in against the authoritative user table; never transmit employee passwords over the current HTTP gateway.
- Concrete command handlers for each supported document type, using only the supplied SQLite transaction and existing stock-posting rules.
- Incremental pull of authoritative changes, ordered acknowledgements, conflict recovery, and reconnect handling.
- Automated unit/integration tests for expired sessions, revoked devices, permission denial, duplicate retries, payload mismatch, rollback, and two-device concurrent requests.
- Flutter analysis, tests, Android build, and real two-phone acceptance testing.

### Command authorization hardening

- Idempotency payload hashing now canonicalizes JSON object keys recursively, so equivalent objects with different key insertion order produce the same hash; array order remains significant.
- Remote command execution rejects users whose assigned role is inactive, in addition to checking the user, device approval, session expiry/revocation, and permission.
- Successful authenticated commands refresh both the remote-session and device last-seen timestamps inside the same database transaction.
- These changes harden the host-side executor only. They do not enable remote login or expose a transaction endpoint; protected transport and session issuance remain prerequisites.

### Automatic authority handover and standby order

The warehouse uses one active write authority at a time. All signed-in users may hold the administrator role as configured by the organization, but administrator status does not create a second independent stock database or permit concurrent authority.

#### Standby order and automatic succession

- Pairing/activation establishes a stable standby sequence for devices. The sequence is stored as device metadata and is not inferred from mutable phone clock values.
- While the current authority is healthy, all other paired devices remain clients and submit business commands to it.
- If the current authority becomes unreachable, eligible standby devices automatically begin a takeover claim. The device whose valid claim is accepted first becomes the next candidate; simultaneous claims are resolved deterministically using the configured standby sequence, then the stable device ID as the final tie-breaker.
- If the newly elected authority becomes unavailable, the same procedure runs again among the remaining eligible devices. Thus succession continues through the standby list rather than stopping after one backup device.
- A device is eligible only if it is paired, approved, not revoked, has a compatible database/schema version, and has the latest acknowledged warehouse log position required for safe promotion. A stale device must first recover missing committed operations or remain read-only.

#### Safety requirements before a device may write

- Authority is a time-limited lease with a monotonically increasing fencing epoch. Every accepted write must carry the current epoch; stale epochs are rejected.
- A candidate must obtain the required quorum/lease acknowledgements from the configured device set before enabling writes. A mere timeout or local belief that the main phone is offline is not sufficient.
- If the devices are partitioned and no safe quorum can be established, they remain read-only for stock-affecting operations. Availability must not be chosen over ledger correctness.
- The previous authority must stop accepting writes when its lease expires or it observes a newer fencing epoch. On reconnection it must not resume authority simply because it is the originally designated main phone.
- On recovery, devices exchange ordered operation logs and acknowledgements. The promoted authority remains authoritative until a controlled handback completes; the original main device does not overwrite newer committed operations with an older database snapshot.
- Backups remain recovery artifacts only. They are not a substitute for an ordered operation log and must never be merged automatically into the live ledger.

#### Implementation boundary

This section records the required behavior; it does not claim that automatic failover is implemented. The current gateway is plain HTTP and supports pairing/status plus backup transfer only. It has no protected authority-election protocol, lease/fencing endpoints, quorum protocol, or incremental transaction replication. Therefore automatic takeover must remain disabled and stock-changing remote operations must not be exposed until protected transport, lease/fencing persistence, election/recovery protocol, and multi-device partition/restart tests are implemented. The next implementation must add these as explicit protocol/database changes and verify them on at least three physical devices (including simultaneous claims, main-device isolation, loss of the first standby, stale-device recovery, and split-network tests).


### Deterministic standby selection policy

- Added `AuthorityElectionPolicy` as a pure, deterministic selector. It chooses only a successor whose configured priority is strictly after the current authority; it never wraps backward to an earlier device.
- Candidates are skipped unless approved, not revoked, enabled for takeover, on the exact required schema version, and caught up to the required acknowledged warehouse log sequence.
- Equal priority values are resolved by stable device ID, and the policy can return the complete ordered succession list for repeated failovers.
- Added focused Flutter tests for first and subsequent succession, revoked/unapproved/offline/stale/schema-mismatched devices, deterministic tie-breaking, no-safe-candidate behavior, and the ordered standby list.
- This is the local selection rule only. It is not a distributed election, does not establish quorum or lease ownership, and is not wired to the HTTP gateway. Stock writes remain disabled for takeover until the protected multi-device protocol is implemented.


#### Priority numbering

- The original/main phone is the authority at priority rank 0 and is not stored as a peer row in `sync_devices`.
- Paired standby phones receive positive priority ranks in the order in which they first become eligible to work. The current authority rank must be known explicitly; if it is unknown, the selector returns no candidate.
- Succession moves strictly forward (0 → 1 → 2 ...). It never wraps back to an earlier authority. This prevents a previously failed phone from unexpectedly reclaiming control during the same failover chain.
