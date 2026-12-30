import 'package:flutter_test/flutter_test.dart';
import 'package:naeemsoft_wms/data/remote_document_draft_validation.dart';

void main() {
  group('normalizeRemoteExpirySplits', () {
    test('defaults only omitted or empty split lists to the line quantity', () {
      expect(
        normalizeRemoteExpirySplits(rawSplits: null, quantity: 2.5),
        <Map<String, Object?>>[
          <String, Object?>{'quantity': 2.5, 'expiry_date': null},
        ],
      );
      expect(
        normalizeRemoteExpirySplits(rawSplits: <Object?>[], quantity: 3),
        <Map<String, Object?>>[
          <String, Object?>{'quantity': 3.0, 'expiry_date': null},
        ],
      );
    });

    test('rejects a supplied non-list instead of silently ignoring it', () {
      expect(
        () => normalizeRemoteExpirySplits(rawSplits: 'invalid', quantity: 1),
        throwsArgumentError,
      );
    });

    test('accepts valid date-only splits and normalizes numeric quantities', () {
      expect(
        normalizeRemoteExpirySplits(
          rawSplits: <Object?>[
            <String, Object?>{'quantity': 1, 'expiry_date': '2027-02-28'},
            <String, Object?>{'quantity': 0.5, 'expiry_date': null},
          ],
          quantity: 1.5,
        ),
        <Map<String, Object?>>[
          <String, Object?>{'quantity': 1.0, 'expiry_date': '2027-02-28'},
          <String, Object?>{'quantity': 0.5, 'expiry_date': null},
        ],
      );
    });

    test('rejects malformed, impossible and non-date-only expiry values', () {
      for (final value in <Object>[
        '2027-2-08', '2027-02-30', '2027-02-08T00:00:00Z', 'tomorrow',
      ]) {
        expect(
          () => normalizeRemoteExpirySplits(
            rawSplits: <Object?>[
              <String, Object?>{'quantity': 1, 'expiry_date': value},
            ],
            quantity: 1,
          ),
          throwsArgumentError,
          reason: 'Should reject $value',
        );
      }
    });

    test('rejects non-positive or non-finite split quantities', () {
      for (final value in <num>[0, -1, double.infinity, double.nan]) {
        expect(
          () => normalizeRemoteExpirySplits(
            rawSplits: <Object?>[
              <String, Object?>{'quantity': value, 'expiry_date': null},
            ],
            quantity: 1,
          ),
          throwsArgumentError,
        );
      }
    });
  });
}
