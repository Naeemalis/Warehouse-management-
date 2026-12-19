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
- Database schema version 33 initializes the transaction-sync protocol tables on both fresh installs and upgrades.
- Added device-scoped remote-session storage (token hashes only) and idempotency receipt storage. These are protocol foundations, not a completed network API.
- Android CI is configured to run on this feature branch.

## Remaining implementation gap

The current device service still transfers verified backup archives; it does not yet provide authenticated employee sessions over a protected transport or a transaction command API. The new receipt table must be written in the same SQLite transaction as each business mutation. The existing HTTP host must not receive employee passwords or claim live shared-stock operation until transport protection, challenge/session authentication, authorization checks, transaction handlers, and client-side integration are implemented and tested.

Do not merge or advertise this branch as live multi-device shared-stock ready yet.
