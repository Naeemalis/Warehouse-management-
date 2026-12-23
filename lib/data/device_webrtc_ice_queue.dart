/// A validated ICE candidate received through the signaling control plane.
class DeviceWebRtcIceCandidate {
  const DeviceWebRtcIceCandidate({
    required this.candidate,
    this.sdpMid,
    this.sdpMLineIndex,
  });

  static const int maxCandidateCharacters = 16 * 1024;

  final String candidate;
  final String? sdpMid;
  final int? sdpMLineIndex;

  void validate() {
    if (candidate.trim().isEmpty ||
        candidate.length > maxCandidateCharacters ||
        (sdpMLineIndex != null && sdpMLineIndex! < 0)) {
      throw ArgumentError('Invalid WebRTC ICE candidate.');
    }
  }

  @override
  bool operator ==(Object other) =>
      other is DeviceWebRtcIceCandidate &&
      other.candidate == candidate &&
      other.sdpMid == sdpMid &&
      other.sdpMLineIndex == sdpMLineIndex;

  @override
  int get hashCode => Object.hash(candidate, sdpMid, sdpMLineIndex);
}

/// Bounded queue for ICE candidates that arrive before the remote SDP.
///
/// Candidates are applied in arrival order only after the caller confirms
/// that setRemoteDescription has completed. This class contains no plugin
/// dependency, so its ordering and overflow behavior can be tested in Dart.
class DeviceWebRtcIceQueue {
  DeviceWebRtcIceQueue({this.maxPendingCandidates = 256})
      : assert(maxPendingCandidates > 0);

  final int maxPendingCandidates;
  final List<DeviceWebRtcIceCandidate> _pending = [];

  int get length => _pending.length;
  bool get isEmpty => _pending.isEmpty;

  void enqueue(DeviceWebRtcIceCandidate candidate) {
    candidate.validate();
    if (_pending.length >= maxPendingCandidates) {
      throw StateError('Too many ICE candidates are pending remote SDP.');
    }
    _pending.add(candidate);
  }

  /// Applies pending candidates sequentially.
  ///
  /// A candidate is removed only after successful application. If [apply]
  /// throws, that candidate and all later candidates remain queued for retry.
  Future<void> flush(
    Future<void> Function(DeviceWebRtcIceCandidate candidate) apply,
  ) async {
    while (_pending.isNotEmpty) {
      final candidate = _pending.first;
      await apply(candidate);
      _pending.removeAt(0);
    }
  }

  void clear() => _pending.clear();
}
