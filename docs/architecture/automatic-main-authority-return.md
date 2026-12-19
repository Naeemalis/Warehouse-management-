# Automatic Return to the Original Main Authority

## Required behavior

The original main phone is the permanent owner of the warehouse's primary authority. A standby phone receives only a temporary, delegated authority when the main phone is unavailable.

When the original main phone returns, authority must return automatically. No administrator approval or manual device selection is required. The handback is automatic, but it is not an unconditional instant switch on network reconnection.

## Safe automatic handback sequence

1. Authenticate the returning main phone using its registered device identity.
2. Keep it read-only while it downloads and verifies every committed operation after its last acknowledged warehouse sequence.
3. Reconcile the ordered transaction log and confirm that the main phone has reached the current warehouse sequence.
4. Obtain quorum confirmation that the active standby lease has been released or expired and that the standby has stopped accepting writes.
5. Increment the fencing epoch. The returning main phone may write only under this newer epoch; every device must reject commands carrying an older epoch.
6. Commit the new main-authority lease, then resume writes on the original main phone.
7. Keep standby devices connected as clients. They do not retain independent write authority.

If any condition cannot be proven, the main phone remains read-only and the current valid authority remains in force until a safe handback can complete. A network ping alone is not proof that the previous authority has stopped writing.

## Implementation status

- Added a pure readiness policy in `lib/data/main_authority_return_readiness.dart` that blocks handback unless authentication, log catch-up, lease release/expiry, a newer fencing epoch, quorum fencing confirmation, and reconciliation are all satisfied.
- Added focused unit tests for each blocking condition.
- This policy is not yet connected to the device gateway or a distributed lease/quorum implementation. It does not itself perform automatic handback or enable stock writes. Protected transport, durable lease coordination, replication, and multi-device tests remain required.
