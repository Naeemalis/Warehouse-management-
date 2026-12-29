# Remote employee sign-in and product catalog acceptance tests

Date: 2026-12-29

Scope: the current read-only remote catalog milestone on
`feature/live-catalog-and-movement-sync`. These checks do not certify remote
stock, invoice, cashbox, or finance operations.

## Test setup

- Device A: Android host with an existing warehouse database, approved employee
  account, at least two approved products, product units, and aliases.
- Device B: Android paired client with the host HTTPS endpoint, device token,
  and pinned certificate fingerprint.
- Record the host database file path and its file size/modified time before the
  client tests. Do not copy or replace either device's database during testing.
- Use a dedicated test employee. Never use a production password in test notes.

## Acceptance matrix

| ID | Action | Expected result |
| --- | --- | --- |
| CAT-01 | On B, sign in with a valid active employee account | Host authenticates; B shows the remote catalog screen and employee identity. |
| CAT-02 | Search by product name, code, category, unit, and alias | Matching host products appear; unrelated products do not. |
| CAT-03 | Refresh the catalog on B | Current approved host products, units, and aliases are returned. |
| CAT-04 | Sign in with a wrong password | Host rejects the attempt; no local employee or warehouse account is created on B. |
| CAT-05 | Remove the `x-employee-session` header from a catalog request | Host returns HTTP 401; no catalog data is returned. |
| CAT-06 | Use a random/unknown employee session token | Host returns HTTP 401. |
| CAT-07 | Expire or revoke the employee session, then refresh | Host returns HTTP 401; client clears the saved employee session and requires sign-in. |
| CAT-08 | Disable the employee account on A, then refresh from B | Host returns HTTP 401. |
| CAT-09 | Change the employee password on A, then refresh from B | Previous session is rejected; new credentials are required. |
| CAT-10 | Revoke or unapprove B as a paired device, then refresh | Host rejects the request; no catalog data is returned. |
| CAT-11 | Stop A or disconnect the network, then open/refresh B | B reports host unavailable and remains blocked; it must not create/open a local warehouse database or show local business screens. |
| CAT-12 | Compare B's local storage/database files before and after sign-in, search, and refresh | No local warehouse database is created and no product/unit/alias rows are imported into a local warehouse database. |
| CAT-13 | Add or change an approved product on A, then refresh B | B reflects the host snapshot; A remains the sole source of truth. |
| CAT-14 | Attempt to open stock, issue, receipt, sales, cashbox, and finance workflows on B | These operations remain unavailable; no local transaction is accepted. |

## Evidence to record

For each test, record the ID, pass/fail, app version, Android version, host/client
device labels, timestamp, HTTP status where observable, and a screenshot of the
result. Do not record passwords, bearer tokens, employee session tokens, private
keys, or full QR payloads.

## Release gate

- CAT-01 through CAT-14 must pass on physical devices before describing the
  remote catalog milestone as physically accepted.
- Any local business database creation on B, any unauthorized catalog response,
  or any local write from a client is a release blocker.
- This manual matrix supplements automated tests; it does not replace them.
- Do not enable remote inventory, document, cashbox, or financial operations
  until their host-side repositories, authorization middleware, idempotency,
  single-writer fencing, and automated integration tests are implemented.
