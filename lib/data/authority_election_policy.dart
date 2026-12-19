/// Deterministic standby selection for the shared warehouse authority.
///
/// This policy only selects the next eligible candidate. It does not grant a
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

  /// Returns the first safe candidate after [currentAuthorityDeviceId].
  ///
  /// Lower priorityRank means earlier activation in the configured standby
  /// order. Stable device ID is the deterministic tie-breaker. Candidates
  /// missing committed log entries or running a different schema are skipped.
  AuthorityCandidate? selectNext({
    required Iterable<AuthorityCandidate> candidates,
    required String? currentAuthorityDeviceId,
    required int requiredSchemaVersion,
    required int requiredLogSequence,
  }) {
    final ordered = candidates
        .where((candidate) =>
            candidate.deviceId != currentAuthorityDeviceId &&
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

    return ordered.isEmpty ? null : ordered.first;
  }

  /// Produces the ordered eligible standby list for successive failovers.
  List<AuthorityCandidate> eligibleStandbyOrder({
    required Iterable<AuthorityCandidate> candidates,
    required String? currentAuthorityDeviceId,
    required int requiredSchemaVersion,
    required int requiredLogSequence,
  }) {
    final ordered = candidates
        .where((candidate) =>
            candidate.deviceId != currentAuthorityDeviceId &&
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
    return List<AuthorityCandidate>.unmodifiable(ordered);
  }
}
