# Device Enrollment Invitation Flow

## Status

Database foundation only. Migration 002 adds invitation storage and links an
enrollment challenge to at most one invitation. No public enrollment route,
token issuer, or WSS endpoint is enabled by this change.

## Security invariants

- Invitations are scoped to exactly one tenant and warehouse.
- Only an authenticated, approved, active primary device may create an invitation.
  The database foreign key proves that the creator exists; the service must
  additionally verify its role, approval status, tenant status, and warehouse
  status inside the transaction.
- Invitations grant only one requested secondary role: manager, cashier, or
  inventory. They can never create another primary device.
- Generate at least 32 cryptographically random bytes for the raw invitation
  token. Return the raw token once to the primary device and store only
  SHA-256(token) in `invitation_token_hash`.
- The invitation is one-time. A successful redemption consumes it in the same
  database transaction that inserts the pending device and its challenge.
- Expiry and revocation are checked using database time, not client time.
- A pending device receives no signaling token and cannot connect to WSS.
- A device remains pending after proving possession of its Ed25519 private key.
  The primary must explicitly approve it before token issuance.

## Required redemption transaction

1. Hash the presented invitation token with SHA-256.
2. Begin a PostgreSQL transaction.
3. Select the invitation by token hash using `FOR UPDATE`; reject missing,
   non-open, expired, or revoked invitations.
4. Load and validate the creator as the currently approved primary device.
   Also require active tenant and warehouse records.
5. Validate the submitted public key (exactly 32 raw Ed25519 bytes), its
   SHA-256 fingerprint, device identifier derivation, and device label.
6. Insert the candidate device with status `pending` and the invitation's
   requested role. A uniqueness conflict must fail closed; do not silently
   attach a different key to an existing device.
7. Generate a fresh 32-byte challenge and short expiry (target two minutes).
   Store only SHA-256(challenge) in `device_auth_challenges`, linked to the
   invitation and pending device.
8. Mark the invitation `consumed`, setting `consumed_at` and
   `consumed_by_device_id`.
9. Commit. Return the raw challenge and canonical transcript fields to the
   joining device over the authenticated enrollment transport.

The row lock serializes concurrent redemption attempts. Exactly one transaction
can consume an open invitation. If any step fails, roll back the device insert,
challenge insert, and invitation update together.

## Challenge verification

- Recompute the canonical enrollment transcript v1 from server-owned records.
- Compare tenant, warehouse, device, fingerprint, invitation, and expiry against
  the invitation, device, and challenge rows.
- Hash the presented challenge and compare it with the stored hash using a
  constant-time comparison.
- Verify the Ed25519 signature using the public key stored for that pending
  device.
- Consume the challenge exactly once in a transaction. A failed signature must
  not approve the device or issue a token.
- Successful proof changes no approval state: the device remains pending.

## Primary approval and token gate

The approval endpoint must authenticate the caller with a trusted NaeemSoft
device token, then independently reload the caller from PostgreSQL and require
an active approved primary device in the same tenant and warehouse. Approval
must lock the target pending device row and record the approving primary
device ID and timestamp. Only then may the trusted token issuer issue a
short-lived signaling token.

A pending, disabled, revoked, suspended-tenant, or suspended-warehouse device
must never receive or refresh a signaling token. Revocation must block refresh
and close active signaling sessions; short token expiry is only a backstop.

## Deliberately excluded

- No public HTTP enrollment endpoints are exposed by this migration.
- No token signing keys, issuer URL, or production secrets are created.
- No WSS, SDP/ICE routing, STUN/TURN credentials, warehouse transaction sync,
  or local QR pairing behavior is changed.
