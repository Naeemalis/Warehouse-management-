import 'package:flutter_test/flutter_test.dart';
import 'package:naeemsoft_wms/data/authority_election_policy.dart';

void main() {
  const policy = AuthorityElectionPolicy();

  AuthorityCandidate candidate({
    required String id,
    required int rank,
    bool approved = true,
    bool revoked = false,
    bool eligible = true,
    int schema = 34,
    int sequence = 120,
  }) {
    return AuthorityCandidate(
      deviceId: id,
      priorityRank: rank,
      isApproved: approved,
      isRevoked: revoked,
      isEligible: eligible,
      schemaVersion: schema,
      lastAcknowledgedSequence: sequence,
    );
  }

  group('AuthorityElectionPolicy', () {
    test('selects the earliest eligible standby after current authority', () {
      final selected = policy.selectNext(
        candidates: [
          candidate(id: 'device-3', rank: 3),
          candidate(id: 'device-2', rank: 2),
          candidate(id: 'device-1', rank: 1),
        ],
        currentAuthorityDeviceId: 'device-1',
        currentAuthorityPriorityRank: null,
        requiredSchemaVersion: 34,
        requiredLogSequence: 120,
      );

      expect(selected?.deviceId, 'device-2');
    });

    test('continues to the third device when the second is current authority', () {
      final selected = policy.selectNext(
        candidates: [
          candidate(id: 'device-1', rank: 1),
          candidate(id: 'device-2', rank: 2),
          candidate(id: 'device-3', rank: 3),
        ],
        currentAuthorityDeviceId: 'device-2',
        currentAuthorityPriorityRank: null,
        requiredSchemaVersion: 34,
        requiredLogSequence: 120,
      );

      expect(selected?.deviceId, 'device-3');
    });

    test('skips revoked, unapproved, ineligible and stale devices', () {
      final selected = policy.selectNext(
        candidates: [
          candidate(id: 'revoked', rank: 1, revoked: true),
          candidate(id: 'pending', rank: 3, approved: false),
          candidate(id: 'offline', rank: 4, eligible: false),
          candidate(id: 'stale', rank: 5, sequence: 119),
          candidate(id: 'schema-mismatch', rank: 6, schema: 33),
          candidate(id: 'safe', rank: 7),
        ],
        currentAuthorityDeviceId: 'main',
        currentAuthorityPriorityRank: 0,
        requiredSchemaVersion: 34,
        requiredLogSequence: 120,
      );

      expect(selected?.deviceId, 'safe');
    });

    test('uses stable device ID as tie-breaker for equal priorities', () {
      final selected = policy.selectNext(
        candidates: [
          candidate(id: 'device-z', rank: 1),
          candidate(id: 'device-a', rank: 1),
        ],
        currentAuthorityDeviceId: 'main',
        currentAuthorityPriorityRank: 0,
        requiredSchemaVersion: 34,
        requiredLogSequence: 120,
      );

      expect(selected?.deviceId, 'device-a');
    });

    test('returns no candidate when no standby has the required log position', () {
      final selected = policy.selectNext(
        candidates: [
          candidate(id: 'device-2', rank: 1, sequence: 119),
          candidate(id: 'device-3', rank: 2, revoked: true),
        ],
        currentAuthorityDeviceId: 'main',
        currentAuthorityPriorityRank: 0,
        requiredSchemaVersion: 34,
        requiredLogSequence: 120,
      );

      expect(selected, isNull);
    });

    test('returns the full ordered succession list', () {
      final ordered = policy.eligibleStandbyOrder(
        candidates: [
          candidate(id: 'device-3', rank: 2),
          candidate(id: 'device-2', rank: 1),
        ],
        currentAuthorityDeviceId: 'main',
        currentAuthorityPriorityRank: 0,
        requiredSchemaVersion: 34,
        requiredLogSequence: 120,
      );

      expect(ordered.map((item) => item.deviceId).toList(),
          ['device-2', 'device-3']);
    });
  });
}
