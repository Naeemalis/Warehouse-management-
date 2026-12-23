import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:naeemsoft_wms/data/device_signaling_client.dart';
import 'package:naeemsoft_wms/data/device_signaling_message.dart';
import 'package:naeemsoft_wms/data/device_webrtc_ice_queue.dart';
import 'package:naeemsoft_wms/data/device_webrtc_negotiation_controller.dart';
import 'package:naeemsoft_wms/data/device_webrtc_session_context.dart';
import 'package:naeemsoft_wms/data/device_transport.dart';

class FakeSignaling implements DeviceSignalingClient {
  final StreamController<DeviceSignalingMessage> incoming =
      StreamController<DeviceSignalingMessage>.broadcast();
  final List<DeviceSignalingMessage> sent = [];
  DeviceSignalingState currentState = DeviceSignalingState.connected;

  @override
  Stream<DeviceSignalingState> get stateChanges => const Stream.empty();
  @override
  Stream<DeviceSignalingMessage> get incomingMessages => incoming.stream;
  @override
  DeviceSignalingState get state => currentState;
  @override
  Future<void> connect(DeviceSignalingConnectionConfig config) async {}
  @override
  Future<void> send(DeviceSignalingMessage message) async => sent.add(message);
  @override
  Future<void> close() async {
    currentState = DeviceSignalingState.disconnected;
  }
}

class FakePeerConnection implements DeviceWebRtcPeerConnectionPort {
  final StreamController<DeviceWebRtcIceCandidate> localCandidates =
      StreamController<DeviceWebRtcIceCandidate>.broadcast();
  final StreamController<DeviceWebRtcDataChannelState> channelStates =
      StreamController<DeviceWebRtcDataChannelState>.broadcast();
  final List<String> operations = [];
  final List<DeviceWebRtcIceCandidate> addedCandidates = [];
  bool closed = false;

  @override
  Stream<DeviceWebRtcIceCandidate> get localIceCandidates =>
      localCandidates.stream;
  @override
  Stream<DeviceWebRtcDataChannelState> get dataChannelStateChanges =>
      channelStates.stream;
  @override
  Future<void> createDataChannel({
    required String label,
    required bool ordered,
  }) async {
    operations.add('channel:$label:$ordered');
  }
  @override
  Future<String> createOffer() async {
    operations.add('createOffer');
    return 'v=0 offer';
  }
  @override
  Future<String> createAnswer() async {
    operations.add('createAnswer');
    return 'v=0 answer';
  }
  @override
  Future<void> setLocalDescription({
    required String type,
    required String sdp,
  }) async {
    operations.add('local:$type');
  }
  @override
  Future<void> setRemoteDescription({
    required String type,
    required String sdp,
  }) async {
    operations.add('remote:$type');
  }
  @override
  Future<void> addIceCandidate(DeviceWebRtcIceCandidate candidate) async {
    operations.add('ice');
    addedCandidates.add(candidate);
  }
  @override
  Future<void> close() async {
    closed = true;
    operations.add('close');
  }
}

DeviceWebRtcSessionContext makeContext(DeviceWebRtcRole role) =>
    DeviceWebRtcSessionContext(
      sessionId: 'session-1',
      tenantId: 'tenant-1',
      warehouseId: 'warehouse-1',
      localDeviceId: role == DeviceWebRtcRole.offerer
          ? 'device-offerer'
          : 'device-answerer',
      peer: DeviceTransportPeer(
        tenantId: 'tenant-1',
        warehouseId: 'warehouse-1',
        deviceId: role == DeviceWebRtcRole.offerer
            ? 'device-answerer'
            : 'device-offerer',
      ),
      role: role,
    );

DeviceSignalingMessage inbound({
  required DeviceWebRtcRole receiverRole,
  required DeviceSignalingMessageType type,
  required String messageId,
  String? description,
}) {
  final receiver = makeContext(receiverRole);
  return DeviceSignalingMessage(
    type: type,
    tenantId: receiver.tenantId,
    warehouseId: receiver.warehouseId,
    sessionId: receiver.sessionId,
    messageId: messageId,
    senderDeviceId: receiver.peer.deviceId,
    recipientDeviceId: receiver.localDeviceId,
    description: description,
    candidate: type == DeviceSignalingMessageType.iceCandidate
        ? 'candidate:remote'
        : null,
    sdpMid: type == DeviceSignalingMessageType.iceCandidate ? '0' : null,
    sdpMLineIndex: type == DeviceSignalingMessageType.iceCandidate ? 0 : null,
  );
}

Future<void> drainMicrotasks() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

void main() {
  test('offerer creates ordered data channel and sends SDP offer', () async {
    final signaling = FakeSignaling();
    final peer = FakePeerConnection();
    var id = 0;
    final controller = DeviceWebRtcNegotiationController(
      context: makeContext(DeviceWebRtcRole.offerer),
      signaling: signaling,
      peerConnection: peer,
      messageIdFactory: () => 'local-${++id}',
    );

    await controller.start();

    expect(peer.operations, [
      'channel:naeemsoft-wms:true',
      'createOffer',
      'local:offer',
    ]);
    expect(signaling.sent.single.type, DeviceSignalingMessageType.offer);
    expect(signaling.sent.single.description, 'v=0 offer');
    expect(controller.state, DeviceWebRtcNegotiationState.negotiating);
    await controller.close();
    await signaling.incoming.close();
    await peer.localCandidates.close();
    await peer.channelStates.close();
  });

  test('offerer applies answer and queued ICE only after remote SDP', () async {
    final signaling = FakeSignaling();
    final peer = FakePeerConnection();
    final controller = DeviceWebRtcNegotiationController(
      context: makeContext(DeviceWebRtcRole.offerer),
      signaling: signaling,
      peerConnection: peer,
      messageIdFactory: () => 'local-id',
    );
    await controller.start();

    signaling.incoming.add(inbound(
      receiverRole: DeviceWebRtcRole.offerer,
      type: DeviceSignalingMessageType.iceCandidate,
      messageId: 'remote-ice',
    ));
    signaling.incoming.add(inbound(
      receiverRole: DeviceWebRtcRole.offerer,
      type: DeviceSignalingMessageType.answer,
      messageId: 'remote-answer',
      description: 'v=0 answer',
    ));
    await drainMicrotasks();

    expect(peer.operations.indexOf('remote:answer'),
        lessThan(peer.operations.indexOf('ice')));
    expect(peer.addedCandidates, hasLength(1));
    expect(controller.state, DeviceWebRtcNegotiationState.sdpNegotiated);
    await controller.close();
    await signaling.incoming.close();
    await peer.localCandidates.close();
  });

  test('answerer receives offer, flushes ICE, and sends answer', () async {
    final signaling = FakeSignaling();
    final peer = FakePeerConnection();
    var id = 0;
    final controller = DeviceWebRtcNegotiationController(
      context: makeContext(DeviceWebRtcRole.answerer),
      signaling: signaling,
      peerConnection: peer,
      messageIdFactory: () => 'answerer-${++id}',
    );
    await controller.start();

    signaling.incoming.add(inbound(
      receiverRole: DeviceWebRtcRole.answerer,
      type: DeviceSignalingMessageType.iceCandidate,
      messageId: 'early-ice',
    ));
    signaling.incoming.add(inbound(
      receiverRole: DeviceWebRtcRole.answerer,
      type: DeviceSignalingMessageType.offer,
      messageId: 'remote-offer',
      description: 'v=0 offer',
    ));
    await drainMicrotasks();

    expect(peer.operations.indexOf('remote:offer'),
        lessThan(peer.operations.indexOf('ice')));
    expect(peer.operations, contains('createAnswer'));
    expect(signaling.sent.single.type, DeviceSignalingMessageType.answer);
    expect(controller.state, DeviceWebRtcNegotiationState.sdpNegotiated);
    await controller.close();
    await signaling.incoming.close();
    await peer.localCandidates.close();
  });

  test('refuses to start when signaling is disconnected', () async {
    final signaling = FakeSignaling()
      ..currentState = DeviceSignalingState.disconnected;
    final peer = FakePeerConnection();
    final controller = DeviceWebRtcNegotiationController(
      context: makeContext(DeviceWebRtcRole.offerer),
      signaling: signaling,
      peerConnection: peer,
      messageIdFactory: () => 'unused',
    );

    await expectLater(controller.start(), throwsStateError);
    expect(peer.operations, isEmpty);
    await controller.close();
    await signaling.incoming.close();
    await peer.localCandidates.close();
  });
  test('connection is connected only after the data channel opens', () async {
    final signaling = FakeSignaling();
    final peer = FakePeerConnection();
    final controller = DeviceWebRtcNegotiationController(
      context: makeContext(DeviceWebRtcRole.offerer),
      signaling: signaling,
      peerConnection: peer,
      messageIdFactory: () => 'local-connected-test',
    );
    await controller.start();

    signaling.incoming.add(inbound(
      receiverRole: DeviceWebRtcRole.offerer,
      type: DeviceSignalingMessageType.answer,
      messageId: 'remote-answer-connected',
      description: 'v=0 answer',
    ));
    await drainMicrotasks();

    expect(controller.state, DeviceWebRtcNegotiationState.sdpNegotiated);
    peer.channelStates.add(DeviceWebRtcDataChannelState.open);
    await drainMicrotasks();
    expect(controller.state, DeviceWebRtcNegotiationState.connected);

    await controller.close();
    await signaling.incoming.close();
    await peer.localCandidates.close();
    await peer.channelStates.close();
  });

  test('inbound close emits closed before closing state stream', () async {
    final signaling = FakeSignaling();
    final peer = FakePeerConnection();
    final controller = DeviceWebRtcNegotiationController(
      context: makeContext(DeviceWebRtcRole.offerer),
      signaling: signaling,
      peerConnection: peer,
      messageIdFactory: () => 'local-close-test',
    );
    final states = <DeviceWebRtcNegotiationState>[];
    final stateSubscription = controller.stateChanges.listen(states.add);

    await controller.start();
    signaling.incoming.add(inbound(
      receiverRole: DeviceWebRtcRole.offerer,
      type: DeviceSignalingMessageType.close,
      messageId: 'remote-close',
    ));
    await drainMicrotasks();

    expect(controller.state, DeviceWebRtcNegotiationState.closed);
    expect(states, contains(DeviceWebRtcNegotiationState.closed));
    expect(peer.closed, isTrue);

    await stateSubscription.cancel();
    await signaling.incoming.close();
    await peer.localCandidates.close();
  });

}
