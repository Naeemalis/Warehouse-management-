/// Safety gate for automatically returning authority to the original main phone.
///
/// This is a deterministic readiness policy only. It does not contact peers,
/// expire a distributed lease, establish quorum, or enable database writes.
enum MainAuthorityReturnStatus {
  ready,
  mainDeviceNotAuthenticated,
  activeStandbyLease,
  mainDeviceBehind,
  fencingEpochNotAdvanced,
  quorumHasNotFencedStandby,
  recoveryNotComplete,
}

class MainAuthorityReturnReadiness {
  const MainAuthorityReturnReadiness();

  MainAuthorityReturnStatus evaluate({
    required bool mainDeviceAuthenticated,
    required bool standbyLeaseReleasedOrExpired,
    required int mainAcknowledgedSequence,
    required int currentWarehouseSequence,
    required int currentFencingEpoch,
    required int mainReturnFencingEpoch,
    required bool quorumConfirmsStandbyFenced,
    required bool recoveryReconciliationComplete,
  }) {
    if (!mainDeviceAuthenticated) {
      return MainAuthorityReturnStatus.mainDeviceNotAuthenticated;
    }
    if (!standbyLeaseReleasedOrExpired) {
      return MainAuthorityReturnStatus.activeStandbyLease;
    }
    if (mainAcknowledgedSequence < currentWarehouseSequence) {
      return MainAuthorityReturnStatus.mainDeviceBehind;
    }
    if (mainReturnFencingEpoch <= currentFencingEpoch) {
      return MainAuthorityReturnStatus.fencingEpochNotAdvanced;
    }
    if (!quorumConfirmsStandbyFenced) {
      return MainAuthorityReturnStatus.quorumHasNotFencedStandby;
    }
    if (!recoveryReconciliationComplete) {
      return MainAuthorityReturnStatus.recoveryNotComplete;
    }
    return MainAuthorityReturnStatus.ready;
  }
}
