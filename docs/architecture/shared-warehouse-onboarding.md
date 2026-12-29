# Shared Warehouse Onboarding and Stock Model

## Decision

NaeemSoft-WMS serves one organization and one warehouse database. Each employee has an individual account and permissions, while all authorized devices operate on the same warehouse records and stock ledger.

The organization profile, invoices, products, suppliers, customers, and stock balances are shared. Users and devices remain separately identifiable.

## First-launch and application-start flow

The first-run choice determines whether this device owns a warehouse database or joins the existing host. These are distinct paths and must never be conflated.

### Create an account for the first time — this device becomes the host

1. The user selects **Create account / First-time registration**.
2. The application creates the warehouse SQLite database on this device only. This device becomes the host and the source of truth for the organization.
3. The organization setup wizard saves language seed, country, currency and organization profile into this host database.
4. The first administrator account is created in this same host database.
5. The host opens the warehouse workspace. Its database is not copied to or independently recreated on client devices.

### Sign in with an existing account — this device becomes a client

1. Before showing employee login, the application connects to the host invitation (scan the host QR), checks the host certificate fingerprint, and completes device enrollment over pinned HTTPS.
2. On every later startup, the client automatically reconnects to the saved host and verifies the host/device state before showing employee login.
3. Employee authentication must be performed by the host against its existing `users` table. Employee accounts and password hashes are not created, copied, or stored in a client warehouse database.
4. The client reads organization settings, permissions, and business data from the host. A client must not open the first-run organization wizard or create a local WMS database.
5. If the host is unavailable, the client remains at the connection screen. It must not fall back to a locally created or stale warehouse database.

### Current implementation boundary

The feature branch implements separate host/client onboarding, TLS certificate import and pinning, NWM5 QR enrollment, and client startup blocking of local database access. Host-side employee login/session issuance and remote repositories for all WMS modules are still pending. Until those are implemented and tested, an enrolled client remains at the host-connection/approval gate and must not enter the local `AuthGate` or local business workspace.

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

This section records the required behavior; it does not claim that automatic failover is implemented. The legacy gateway code is plain HTTP and contains pairing/status plus backup-transfer handlers, but the current branch now prevents the HTTP listener from starting until authenticated TLS is implemented. It has no protected authority-election protocol, lease/fencing endpoints, quorum protocol, or incremental transaction replication. Therefore automatic takeover must remain disabled and stock-changing remote operations must not be exposed until protected transport, lease/fencing persistence, election/recovery protocol, and multi-device partition/restart tests are implemented. The next implementation must add these as explicit protocol/database changes and verify them on at least three physical devices (including simultaneous claims, main-device isolation, loss of the first standby, stale-device recovery, and split-network tests).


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

## Approved host-first onboarding decision (2026-12-29)

This section supersedes the earlier "Existing account" flow above wherever they conflict.

### Any platform may create the warehouse

- The first device that completes "First-time registration" creates the first administrator account and initializes the single authoritative warehouse database on that device.
- The first device may be Android or Windows. Platform type does not determine authority; the registered host role does.
- The host retains the authoritative warehouse database. It is the only database allowed to commit warehouse business writes at a time.
- The first administrator then creates employee accounts and assigns roles/permissions from the host workspace.

### Joining an existing warehouse

The first-launch screen must offer two explicit choices:

1. **First-time registration** — create a new warehouse on this device. This path is available only when this device is not already configured as a client and the user confirms that they intend to create a new organization.
2. **Sign in to an existing warehouse** — connect to an already-created host first, then authenticate an employee against the host's existing users table. A joining user must never create a local first-admin account or a second warehouse database.

The existing-warehouse path must:
- Discover or scan a host invitation QR that identifies the warehouse and host endpoint, then verify the host identity before sending credentials.
- Authenticate the employee against the host's user records; local employee accounts/password hashes must not be created or copied to the joining device.
- Load the employee's host-issued session and permissions. Device approval and employee authentication are separate checks.
- Show the same live warehouse records served by the host. A client must not silently fall back to a newly initialized local warehouse database when the host is unavailable.
- Keep only the minimum device identity and session material in platform secure storage. No independent client-side products, stock ledger, invoices, cashbox, or accounting database is permitted by this design.
- If the host is unreachable, refuse sign-in and stock-affecting operations with a clear connection status. Do not claim that an operation was committed.

### Host discovery and network behavior

- QR pairing is the supported initial discovery and trust-bootstrap path for local Wi-Fi, LAN, or hotspot networks. A network scan may be added later but must not auto-trust an unknown host.
- The host may be Windows or Android. The joining device must not assume that the host is a phone.
- SIM/mobile-data access across different networks requires a separately deployed secure relay or rendezvous service; do not display a QR for an unsupported direct internet route.
- The QR must identify a short-lived enrollment request and a verifiable host identity. It must not contain employee passwords, reusable bearer secrets, or private keys.

### Single-writer and session safety

- The host validates device approval, employee status, role and per-user permissions for every operation.
- Business mutations execute on the host database in one SQLite transaction, including the document, stock movements, audit event, and idempotency receipt.
- Stable operation IDs and replay protection prevent duplicate invoices/payments after retries.
- A disconnected client cannot commit a transaction. It must not create a second local ledger and later merge it.
- Any future authority transfer is a separate, explicitly fenced handover protocol. A client does not become host merely because the current host is offline.

### Implementation boundary and required migration

The current Flutter application is local-database-centric: WmsDatabase.database opens/creates a SQLite database on each platform, and most business screens call it directly. The current AuthGate authenticates only against that local database. The existing device gateway is not a complete remote employee-login or transaction API. Therefore this decision is an approved target architecture, not a claim that the feature is already implemented.

Implementation must proceed in gated stages:
1. Introduce explicit onboarding modes and a persistent host/client installation role without altering or deleting existing warehouse databases.
2. Build a secure host invitation and device enrollment flow. The checked-in service must be audited for its actual transport implementation; documentation alone is not evidence of TLS. Never send employee credentials over plain HTTP.
3. Add host-side employee authentication and revocable, host-issued remote sessions over verified encrypted transport.
4. Introduce remote repositories/API handlers for every business module so client screens no longer open or write a local warehouse database.
5. Route every client mutation to the host and implement atomic posting, authorization, idempotency, ordered acknowledgements, and recovery.
6. Run Android-host/Windows-client and Windows-host/Android-client acceptance tests, including denied credentials, revoked devices, network loss, retries, concurrent requests, and restart recovery.

Do not remove, migrate, overwrite, or recreate an existing user's database as part of the onboarding change. Do not expose client mode as production-ready until the client business screens use the host API and both host-platform directions pass integration tests.

### Organization settings inheritance and per-device language

- The host is the sole source of truth for the organization name, country, currency code, currency precision, and organization profile.
- A joining client must not display or require the first-run organization setup wizard. After secure enrollment and host authentication are implemented, it must read the organization settings from the host.
- The application interface language is a device-local presentation preference. A client may choose Arabic, English, or French for its own interface without changing the host's organization settings or the interface language on other devices. The preference is persisted locally in platform secure storage under a device-specific key, independently of the warehouse database. The app loads this local preference on startup; changing it does not update the host's organization language setting.
- The client's locally selected interface language must not be mistaken for an organization-wide setting. Currency, country, and organization identity remain host-controlled.
- Current implementation status: a fresh client can scan a TLS-pinned host QR and enroll without creating a local warehouse database. A previously paired client reconnects to the host at startup. Host-side employee login, remote business repositories, and live shared operations are still pending.


### TLS enrollment and fail-closed business-data boundary (2026-12-29)

- The active host path uses `HttpServer.bindSecure` and stores the TLS certificate/private key in platform secure storage.
- The client accepts only the certificate fingerprint carried by the NWM5 host QR; HTTP is rejected and no HTTPS-to-HTTP downgrade exists.
- A joining client stores its host identity and device credential in secure storage without opening or creating a local warehouse database.
- A previously paired client automatically checks the host over pinned HTTPS at startup. If the host is unavailable, it stays blocked and never opens a local warehouse database.
- Device enrollment is implemented, but employee authentication at the host and remote WMS business repositories are not. Client business functions remain disabled until the host-side login and each remote module are implemented and tested.

