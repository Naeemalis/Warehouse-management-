import 'package:flutter_test/flutter_test.dart';
import 'package:naeemsoft_wms/data/device_webrtc_ice_queue.dart';

void main() {
  DeviceWebRtcIceCandidate candidate(String value) =>
      DeviceWebRtcIceCandidate(candidate: value, sdpMid: '0', sdpMLineIndex: 0);

  group('DeviceWebRtcIceCandidate', () {
    test('accepts a valid candidate', () {
      expect(candidate('candidate:1').validate, returnsNormally);
    });

    test('rejects an empty candidate', () {
      expect(candidate(' ').validate, throwsArgumentError);
    });

    test('rejects an oversized candidate', () {
      expect(
        candidate('x' * (DeviceWebRtcIceCandidate.maxCandidateCharacters + 1))
            .validate,
        throwsArgumentError,
      );
    });

    test('rejects a negative media line index', () {
      expect(
        DeviceWebRtcIceCandidate(
          candidate: 'candidate:1',
          sdpMLineIndex: -1,
        ).validate,
        throwsArgumentError,
      );
    });
  });

  group('DeviceWebRtcIceQueue', () {
    test('flushes candidates sequentially in arrival order', () async {
      final queue = DeviceWebRtcIceQueue();
      queue.enqueue(candidate('candidate:1'));
      queue.enqueue(candidate('candidate:2'));
      queue.enqueue(candidate('candidate:3'));
      final applied = <String>[];

      await queue.flush((value) async {
        applied.add(value.candidate);
      });

      expect(applied, ['candidate:1', 'candidate:2', 'candidate:3']);
      expect(queue.isEmpty, isTrue);
    });

    test('retains failed candidate and later candidates for retry', () async {
      final queue = DeviceWebRtcIceQueue();
      queue.enqueue(candidate('candidate:1'));
      queue.enqueue(candidate('candidate:2'));

      await expectLater(
        queue.flush((value) async {
          if (value.candidate == 'candidate:1') {
            throw StateError('temporary peer connection failure');
          }
        }),
        throwsStateError,
      );

      expect(queue.length, 2);
      final retried = <String>[];
      await queue.flush((value) async => retried.add(value.candidate));
      expect(retried, ['candidate:1', 'candidate:2']);
      expect(queue.isEmpty, isTrue);
    });

    test('rejects queue overflow', () {
      final queue = DeviceWebRtcIceQueue(maxPendingCandidates: 1);
      queue.enqueue(candidate('candidate:1'));

      expect(
        () => queue.enqueue(candidate('candidate:2')),
        throwsStateError,
      );
      expect(queue.length, 1);
    });

    test('clear removes all pending candidates', () {
      final queue = DeviceWebRtcIceQueue();
      queue.enqueue(candidate('candidate:1'));
      queue.clear();

      expect(queue.isEmpty, isTrue);
    });
  });
}
