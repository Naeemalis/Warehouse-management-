import 'dart:async';

import 'package:flutter_webrtc/flutter_webrtc.dart' as webrtc;

import 'device_webrtc_ice_queue.dart';
import 'device_webrtc_negotiation_controller.dart';

/// Concrete flutter_webrtc 1.8.x adapter for the negotiation port.
///
/// ICE servers and their short-lived TURN credentials are injected by the
/// caller. This adapter deliberately exposes no warehouse/business payload
/// API and requests no camera or microphone access.
class FlutterWebRtcPeerConnectionAdapter
    implements DeviceWebRtcPeerConnectionPort {
  FlutterWebRtcPeerConnectionAdapter._(this._peerConnection) {
    _peerConnection.onIceCandidate = _handleLocalIceCandidate;
    _peerConnection.onDataChannel = _attachDataChannel;
  }

  static Future<FlutterWebRtcPeerConnectionAdapter> create({
    required Map<String, dynamic> configuration,
    Map<String, dynamic> constraints = const <String, dynamic>{},
  }) async {
    final peerConnection = await webrtc.createPeerConnection(
      Map<String, dynamic>.from(configuration),
      Map<String, dynamic>.from(constraints),
    );
    return FlutterWebRtcPeerConnectionAdapter._(peerConnection);
  }

  final webrtc.RTCPeerConnection _peerConnection;
  final StreamController<DeviceWebRtcIceCandidate> _localIceCandidates =
      StreamController<DeviceWebRtcIceCandidate>.broadcast();
  final StreamController<DeviceWebRtcDataChannelState> _channelStates =
      StreamController<DeviceWebRtcDataChannelState>.broadcast();

  webrtc.RTCDataChannel? _dataChannel;
  bool _closed = false;

  @override
  Stream<DeviceWebRtcIceCandidate> get localIceCandidates =>
      _localIceCandidates.stream;

  @override
  Stream<DeviceWebRtcDataChannelState> get dataChannelStateChanges =>
      _channelStates.stream;

  void _handleLocalIceCandidate(webrtc.RTCIceCandidate candidate) {
    final value = candidate.candidate;
    if (_closed || value == null || value.trim().isEmpty) return;
    _localIceCandidates.add(DeviceWebRtcIceCandidate(
      candidate: value,
      sdpMid: candidate.sdpMid,
      sdpMLineIndex: candidate.sdpMLineIndex,
    ));
  }

  void _attachDataChannel(webrtc.RTCDataChannel channel) {
    if (_closed) {
      unawaited(channel.close());
      return;
    }
    if (_dataChannel != null && !identical(_dataChannel, channel)) {
      // This session contract intentionally negotiates exactly one channel.
      unawaited(channel.close());
      return;
    }
    _dataChannel = channel;
    channel.onDataChannelState = _handleDataChannelState;
    final current = channel.state;
    if (current != null) _emitChannelState(current);
  }

  void _handleDataChannelState(webrtc.RTCDataChannelState state) {
    _emitChannelState(state);
  }

  void _emitChannelState(webrtc.RTCDataChannelState state) {
    if (_closed || _channelStates.isClosed) return;
    switch (state) {
      case webrtc.RTCDataChannelState.RTCDataChannelConnecting:
        _channelStates.add(DeviceWebRtcDataChannelState.connecting);
      case webrtc.RTCDataChannelState.RTCDataChannelOpen:
        _channelStates.add(DeviceWebRtcDataChannelState.open);
      case webrtc.RTCDataChannelState.RTCDataChannelClosing:
        _channelStates.add(DeviceWebRtcDataChannelState.closing);
      case webrtc.RTCDataChannelState.RTCDataChannelClosed:
        _channelStates.add(DeviceWebRtcDataChannelState.closed);
    }
  }

  @override
  Future<void> createDataChannel({
    required String label,
    required bool ordered,
  }) async {
    if (_closed) throw StateError('Peer connection is closed.');
    if (_dataChannel != null) {
      throw StateError('This session already has a data channel.');
    }
    final init = webrtc.RTCDataChannelInit()..ordered = ordered;
    final channel = await _peerConnection.createDataChannel(label, init);
    _attachDataChannel(channel);
  }

  @override
  Future<String> createOffer() async {
    if (_closed) throw StateError('Peer connection is closed.');
    final description = await _peerConnection.createOffer();
    final sdp = description.sdp;
    if (description.type != 'offer' || sdp == null || sdp.trim().isEmpty) {
      throw StateError('flutter_webrtc returned an invalid SDP offer.');
    }
    return sdp;
  }

  @override
  Future<String> createAnswer() async {
    if (_closed) throw StateError('Peer connection is closed.');
    final description = await _peerConnection.createAnswer();
    final sdp = description.sdp;
    if (description.type != 'answer' || sdp == null || sdp.trim().isEmpty) {
      throw StateError('flutter_webrtc returned an invalid SDP answer.');
    }
    return sdp;
  }

  @override
  Future<void> setLocalDescription({
    required String type,
    required String sdp,
  }) async {
    if (_closed) throw StateError('Peer connection is closed.');
    await _peerConnection.setLocalDescription(
      webrtc.RTCSessionDescription(sdp, type),
    );
  }

  @override
  Future<void> setRemoteDescription({
    required String type,
    required String sdp,
  }) async {
    if (_closed) throw StateError('Peer connection is closed.');
    await _peerConnection.setRemoteDescription(
      webrtc.RTCSessionDescription(sdp, type),
    );
  }

  @override
  Future<void> addIceCandidate(DeviceWebRtcIceCandidate candidate) async {
    if (_closed) throw StateError('Peer connection is closed.');
    candidate.validate();
    await _peerConnection.addCandidate(webrtc.RTCIceCandidate(
      candidate.candidate,
      candidate.sdpMid,
      candidate.sdpMLineIndex,
    ));
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _peerConnection.onIceCandidate = null;
    _peerConnection.onDataChannel = null;
    try {
      await _peerConnection.close();
    } finally {
      try {
        await _peerConnection.dispose();
      } finally {
        await _localIceCandidates.close();
        await _channelStates.close();
      }
    }
  }
}
