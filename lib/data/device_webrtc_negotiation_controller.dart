import 'dart:async';

import 'device_signaling_client.dart';
import 'device_signaling_message.dart';
import 'device_webrtc_ice_queue.dart';
import 'device_webrtc_session_context.dart';
import 'device_webrtc_signaling_guard.dart';

enum DeviceWebRtcNegotiationState {
  idle,
  negotiating,
  sdpNegotiated,
  connected,
  closed,
  failed,
}

/// Narrow adapter over the WebRTC peer connection API.
///
/// A concrete flutter_webrtc adapter can implement this interface after the
/// platform API is verified. No business data is exposed by this contract.
enum DeviceWebRtcDataChannelState { connecting, open, closing, closed }

abstract interface class DeviceWebRtcPeerConnectionPort {
  Stream<DeviceWebRtcIceCandidate> get localIceCandidates;

  Stream<DeviceWebRtcDataChannelState> get dataChannelStateChanges;

  Future<void> createDataChannel({
    required String label,
    required bool ordered,
  });

  Future<String> createOffer();

  Future<String> createAnswer();

  Future<void> setLocalDescription({
    required String type,
    required String sdp,
  });

  Future<void> setRemoteDescription({
    required String type,
    required String sdp,
  });

  Future<void> addIceCandidate(DeviceWebRtcIceCandidate candidate);

  Future<void> close();
}

/// Coordinates SDP and ICE exchange for one already-authorized peer session.
///
/// This class does not authenticate devices, implement signaling transport,
/// expose DataChannel payloads, or authorize warehouse operations. Those
/// responsibilities remain separate prerequisites for production sync.
class DeviceWebRtcNegotiationController {
  DeviceWebRtcNegotiationController({
    required this.context,
    required this.signaling,
    required this.peerConnection,
    required this.messageIdFactory,
    DeviceWebRtcSignalingGuard? signalingGuard,
    DeviceWebRtcIceQueue? iceQueue,
  })  : signalingGuard = signalingGuard ??
            DeviceWebRtcSignalingGuard(context: context),
        iceQueue = iceQueue ?? DeviceWebRtcIceQueue();

  final DeviceWebRtcSessionContext context;
  final DeviceSignalingClient signaling;
  final DeviceWebRtcPeerConnectionPort peerConnection;
  final DeviceWebRtcSignalingGuard signalingGuard;
  final DeviceWebRtcIceQueue iceQueue;

  /// Must return a fresh, unpredictable identifier for every envelope.
  final String Function() messageIdFactory;

  final StreamController<DeviceWebRtcNegotiationState> _states =
      StreamController<DeviceWebRtcNegotiationState>.broadcast();

  StreamSubscription<DeviceSignalingMessage>? _signalingSubscription;
  StreamSubscription<DeviceWebRtcIceCandidate>? _iceSubscription;
  StreamSubscription<DeviceWebRtcDataChannelState>? _dataChannelSubscription;
  Future<void> _messageTail = Future<void>.value();
  DeviceWebRtcNegotiationState _state = DeviceWebRtcNegotiationState.idle;
  bool _remoteDescriptionSet = false;
  bool _dataChannelOpen = false;
  bool _closing = false;
  Future<void>? _disposeFuture;

  Stream<DeviceWebRtcNegotiationState> get stateChanges => _states.stream;

  DeviceWebRtcNegotiationState get state => _state;

  Future<void> start() async {
    if (_state != DeviceWebRtcNegotiationState.idle) {
      throw StateError('WebRTC negotiation can only be started once.');
    }
    context.validate();
    if (signaling.state != DeviceSignalingState.connected) {
      throw StateError('Signaling must be connected before WebRTC negotiation.');
    }

    _setState(DeviceWebRtcNegotiationState.negotiating);
    _signalingSubscription = signaling.incomingMessages.listen(
      _queueInboundMessage,
      onError: _fail,
    );
    _iceSubscription = peerConnection.localIceCandidates.listen(
      (candidate) => _queueOperation(() => _sendIceCandidate(candidate)),
      onError: _fail,
    );
    _dataChannelSubscription = peerConnection.dataChannelStateChanges.listen(
      _handleDataChannelState,
      onError: _fail,
    );

    try {
      if (context.role == DeviceWebRtcRole.offerer) {
        await peerConnection.createDataChannel(label: 'naeemsoft-wms', ordered: true);
        final offer = await peerConnection.createOffer();
        if (offer.trim().isEmpty) {
          throw StateError('WebRTC returned an empty SDP offer.');
        }
        await peerConnection.setLocalDescription(type: 'offer', sdp: offer);
        await _sendSdp(DeviceSignalingMessageType.offer, offer);
      }
    } catch (error, stackTrace) {
      _fail(error, stackTrace);
      rethrow;
    }
  }

  void _queueInboundMessage(DeviceSignalingMessage message) {
    _queueOperation(() => _handleInboundMessage(message));
  }

  void _queueOperation(Future<void> Function() operation) {
    _messageTail = _messageTail.then((_) => operation()).catchError(
      (Object error, StackTrace stackTrace) {
        _fail(error, stackTrace);
      },
    );
  }

  Future<void> _handleInboundMessage(DeviceSignalingMessage message) async {
    if (_closing || _state == DeviceWebRtcNegotiationState.closed) return;
    if (_state != DeviceWebRtcNegotiationState.negotiating &&
        _state != DeviceWebRtcNegotiationState.sdpNegotiated &&
        _state != DeviceWebRtcNegotiationState.connected) {
      throw StateError('Signaling arrived outside an active negotiation.');
    }

    signalingGuard.validateAndAccept(message);

    switch (message.type) {
      case DeviceSignalingMessageType.iceCandidate:
        final candidate = DeviceWebRtcIceCandidate(
          candidate: message.candidate!,
          sdpMid: message.sdpMid,
          sdpMLineIndex: message.sdpMLineIndex,
        );
        if (_remoteDescriptionSet) {
          await peerConnection.addIceCandidate(candidate);
        } else {
          iceQueue.enqueue(candidate);
        }
      case DeviceSignalingMessageType.offer:
        if (context.role != DeviceWebRtcRole.answerer ||
            _remoteDescriptionSet) {
          throw StateError('Unexpected or repeated SDP offer.');
        }
        await peerConnection.setRemoteDescription(
          type: 'offer',
          sdp: message.description!,
        );
        _remoteDescriptionSet = true;
        await iceQueue.flush(peerConnection.addIceCandidate);
        final answer = await peerConnection.createAnswer();
        if (answer.trim().isEmpty) {
          throw StateError('WebRTC returned an empty SDP answer.');
        }
        await peerConnection.setLocalDescription(type: 'answer', sdp: answer);
        await _sendSdp(DeviceSignalingMessageType.answer, answer);
        _markSdpNegotiated();
      case DeviceSignalingMessageType.answer:
        if (context.role != DeviceWebRtcRole.offerer ||
            _remoteDescriptionSet) {
          throw StateError('Unexpected or repeated SDP answer.');
        }
        await peerConnection.setRemoteDescription(
          type: 'answer',
          sdp: message.description!,
        );
        _remoteDescriptionSet = true;
        await iceQueue.flush(peerConnection.addIceCandidate);
        _markSdpNegotiated();
      case DeviceSignalingMessageType.close:
        _closing = true;
        _setState(DeviceWebRtcNegotiationState.closed);
        await _disposeResources();
    }
  }

  void _markSdpNegotiated() {
    _setState(_dataChannelOpen
        ? DeviceWebRtcNegotiationState.connected
        : DeviceWebRtcNegotiationState.sdpNegotiated);
  }

  void _handleDataChannelState(DeviceWebRtcDataChannelState next) {
    if (_closing || _state == DeviceWebRtcNegotiationState.closed ||
        _state == DeviceWebRtcNegotiationState.failed) {
      return;
    }
    if (next == DeviceWebRtcDataChannelState.open) {
      _dataChannelOpen = true;
      if (_state == DeviceWebRtcNegotiationState.sdpNegotiated) {
        _setState(DeviceWebRtcNegotiationState.connected);
      }
      return;
    }
    if (next == DeviceWebRtcDataChannelState.closed) {
      _dataChannelOpen = false;
      _closing = true;
      _setState(DeviceWebRtcNegotiationState.closed);
      unawaited(_disposeResources());
    }
  }

  Future<void> _sendIceCandidate(
    DeviceWebRtcIceCandidate candidate,
  ) async {
    if (_closing ||
        (_state != DeviceWebRtcNegotiationState.negotiating &&
            _state != DeviceWebRtcNegotiationState.sdpNegotiated &&
            _state != DeviceWebRtcNegotiationState.connected)) {
      return;
    }
    candidate.validate();
    await _send(
      type: DeviceSignalingMessageType.iceCandidate,
      candidate: candidate.candidate,
      sdpMid: candidate.sdpMid,
      sdpMLineIndex: candidate.sdpMLineIndex,
    );
  }

  Future<void> _sendSdp(
    DeviceSignalingMessageType type,
    String description,
  ) =>
      _send(type: type, description: description);

  Future<void> _send({
    required DeviceSignalingMessageType type,
    String? description,
    String? candidate,
    String? sdpMid,
    int? sdpMLineIndex,
  }) async {
    final message = DeviceSignalingMessage(
      type: type,
      tenantId: context.tenantId,
      warehouseId: context.warehouseId,
      sessionId: context.sessionId,
      messageId: messageIdFactory(),
      senderDeviceId: context.localDeviceId,
      recipientDeviceId: context.peer.deviceId,
      description: description,
      candidate: candidate,
      sdpMid: sdpMid,
      sdpMLineIndex: sdpMLineIndex,
    );
    message.validate();
    await signaling.send(message);
  }

  Future<void> close() async {
    if (_state == DeviceWebRtcNegotiationState.closed) {
      await _disposeResources();
      return;
    }
    if (_state == DeviceWebRtcNegotiationState.failed) {
      await _disposeResources();
      return;
    }

    // Stop accepting new inbound/ICE work, then let already queued work finish
    // before sending the close envelope and disposing the peer connection.
    _closing = true;
    await _messageTail;

    if (_state == DeviceWebRtcNegotiationState.closed ||
        _state == DeviceWebRtcNegotiationState.failed) {
      await _disposeResources();
      return;
    }

    try {
      if (_state == DeviceWebRtcNegotiationState.negotiating ||
          _state == DeviceWebRtcNegotiationState.sdpNegotiated ||
          _state == DeviceWebRtcNegotiationState.connected) {
        await _send(type: DeviceSignalingMessageType.close);
      }
    } finally {
      _setState(DeviceWebRtcNegotiationState.closed);
      await _disposeResources();
    }
  }

  void _fail(Object error, [StackTrace? stackTrace]) {
    if (_state == DeviceWebRtcNegotiationState.closed ||
        _state == DeviceWebRtcNegotiationState.failed) {
      return;
    }
    _setState(DeviceWebRtcNegotiationState.failed);
    unawaited(_disposeResources());
  }

  void _setState(DeviceWebRtcNegotiationState next) {
    if (_state == next) return;
    _state = next;
    if (!_states.isClosed) _states.add(next);
  }

  Future<void> _disposeResources() =>
      _disposeFuture ??= _disposeResourcesOnce();

  Future<void> _disposeResourcesOnce() async {
    await _signalingSubscription?.cancel();
    await _iceSubscription?.cancel();
    await _dataChannelSubscription?.cancel();
    iceQueue.clear();
    signalingGuard.clear();
    try {
      await peerConnection.close();
    } finally {
      // State changes must be emitted before closing this stream.
      await _states.close();
    }
  }
}
