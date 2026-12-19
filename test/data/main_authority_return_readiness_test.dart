import 'package:flutter_test/flutter_test.dart';
import 'package:naeemsoft_wms/data/main_authority_return_readiness.dart';

void main() {
  const policy = MainAuthorityReturnReadiness();

  MainAuthorityReturnStatus evaluate({
    bool authenticated = true,
    bool leaseReleased = true,
    int mainSequence = 250,
    int warehouseSequence = 250,
    int currentEpoch = 8,
    int returnEpoch = 9,
    bool quorumFenced = true,
    bool reconciled = true,
  }) {
    return policy.evaluate(
      mainDeviceAuthenticated: authenticated,
      standbyLeaseReleasedOrExpired: leaseReleased,
      mainAcknowledgedSequence: mainSequence,
      currentWarehouseSequence: warehouseSequence,
      currentFencingEpoch: currentEpoch,
      mainReturnFencingEpoch: returnEpoch,
      quorumConfirmsStandbyFenced: quorumFenced,
      recoveryReconciliationComplete: reconciled,
    );
  }

  group('MainAuthorityReturnReadiness', () {
    test('allows automatic return when every safety condition is met', () {
      expect(evaluate(), MainAuthorityReturnStatus.ready);
    });

    test('requires the original main phone to authenticate', () {
      expect(evaluate(authenticated: false),
          MainAuthorityReturnStatus.mainDeviceNotAuthenticated);
    });

    test('does not return while the standby lease is active', () {
      expect(evaluate(leaseReleased: false),
          MainAuthorityReturnStatus.activeStandbyLease);
    });

    test('waits until the main phone catches up with the warehouse log', () {
      expect(evaluate(mainSequence: 249),
          MainAuthorityReturnStatus.mainDeviceBehind);
    });

    test('requires a strictly newer fencing epoch', () {
      expect(evaluate(returnEpoch: 8),
          MainAuthorityReturnStatus.fencingEpochNotAdvanced);
    });

    test('requires quorum confirmation that standby writes are fenced', () {
      expect(evaluate(quorumFenced: false),
          MainAuthorityReturnStatus.quorumHasNotFencedStandby);
    });

    test('requires recovery reconciliation to finish', () {
      expect(evaluate(reconciled: false),
          MainAuthorityReturnStatus.recoveryNotComplete);
    });
  });
}
