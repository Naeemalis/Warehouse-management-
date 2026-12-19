/// Deterministic standby selection for the shared warehouse authority.
///
/// This policy only selects the next safe candidate. It does not grant a
/// lease, prove that the previous authority has stopped, or enable stock writes.
/// Those actions require the protected distributed lease/quorum protocol.
class AuthorityCandidate {
  const AuthorityCandidate({
    required this.deviceId,
    required this.priorityRank,
    required this.isApproved,
    required this.isRevoked,
    required this.isEligible,
    required this.schemaVersion,
    required this.lastAcknowledgedSequence,
  });

  final String deviceId;
  final int priorityRank;
  final bool isApproved;
  final bool isRevoked;
  final bool isEligible;
  final int schemaVersion;
  final int lastAcknowledgedSequence;

  bool canTakeOver({
    required int requiredSchemaVersion,
    required int requiredLogSequence,
  }) {
    return deviceId.isNotEmpty &&
        priorityRank > 0 &&
        isApproved &&
        !isRevoked &&
        isEligible &&
        schemaVersion == requiredSchemaVersion &&
        lastAcknowledgedSequence >= requiredLogSequence;
  }
}

class AuthorityElectionPolicy {
  const AuthorityElectionPolicy();

  int? _currentRank(
    Iterable<AuthorityCandidate> candidates,
    String? currentAuthorityDeviceId,
    int? currentAuthorityPriorityRank,
  ) {
    if (currentAuthorityDeviceId == null) return 0;
    for (final candidate in candidates) {
      if (candidate.deviceId == currentAuthorityDeviceId) {
        return candidate.priorityRank;
      }
    }
    // The original host is not a row in sync_devices. Its explicit rank
    // (normally 0) must be supplied; unknown ranks fail closed.
    return currentAuthorityPriorityRank;
  }

  List<AuthorityCandidate> _orderedCandidates({
    required Iterable<AuthorityCandidate> candidates,
    required String? currentAuthorityDeviceId,
    required int? currentAuthorityPriorityRank,
    required int requiredSchemaVersion,
    required int requiredLogSequence,
  }) {
    final all = candidates.toList(growable: false);
    final currentRank = _currentRank(
      all, currentAuthorityDeviceId, currentAuthorityPriorityRank,
    );
    if (currentRank == null) return const <AuthorityCandidate>[];

    final ordered = all
        .where((candidate) =>
            candidate.priorityRank > currentRank &&
            candidate.canTakeOver(
              requiredSchemaVersion: requiredSchemaVersion,
              requiredLogSequence: requiredLogSequence,
            ))
        .toList()
      ..sort((a, b) {
        final byPriority = a.priorityRank.compareTo(b.priorityRank);
        return byPriority != 0
            ? byPriority
            : a.deviceId.compareTo(b.deviceId);
      });
    return ordered;
  }

  /// Selects the next standby strictly after the current authority.
  ///
  /// Priority ranks never wrap around: if rank 2 fails, rank 3 is next;
  /// rank 1 is not re-elected from an older position.
  AuthorityCandidate? selectNext({
    required Iterable<AuthorityCandidate> candidates,
    required String? currentAuthorityDeviceId,
    required int? currentAuthorityPriorityRank,
    required int requiredSchemaVersion,
    required int requiredLogSequence,
  }) {
    final ordered = _orderedCandidates(
      candidates: candidates,
      currentAuthorityDeviceId: currentAuthorityDeviceId,
      currentAuthorityPriorityRank: currentAuthorityPriorityRank,
      requiredSchemaVersion: requiredSchemaVersion,
      requiredLogSequence: requiredLogSequence,
    );
    return ordered.isEmpty ? null : ordered.first;
  }

  /// Returns every eligible successor in strict standby order.
  List<AuthorityCandidate> eligibleStandbyOrder({
    required Iterable<AuthorityCandidate> candidates,
    required String? currentAuthorityDeviceId,
    required int? currentAuthorityPriorityRank,
    required int requiredSchemaVersion,
    required int requiredLogSequence,
  }) {
    return List<AuthorityCandidate>.unmodifiable(_orderedCandidates(
      candidates: candidates,
      currentAuthorityDeviceId: currentAuthorityDeviceId,
      currentAuthorityPriorityRank: currentAuthorityPriorityRank,
      requiredSchemaVersion: requiredSchemaVersion,
      requiredLogSequence: requiredLogSequence,
    ));
  }
}
