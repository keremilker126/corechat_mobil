import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'models.dart';
import 'realtime_service.dart';
import 'voice_background_service.dart';

class VoiceCallSession extends ChangeNotifier {
  VoiceCallSession(this.realtime);

  final RealtimeService realtime;
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  final Map<String, RTCPeerConnection> _groupPeers = {};
  final Map<String, VoiceRoomParticipant> _participants = {};
  final Map<String, double> _volumes = {};
  final Map<String, RTCVideoRenderer> _remoteRenderers = {};
  final Map<String, MediaStream> _remoteStreams = {};
  final List<RTCIceCandidate> _pendingDirectLocalCandidates = [];
  final List<RTCIceCandidate> _pendingDirectCandidates = [];
  final Map<String, List<RTCIceCandidate>> _pendingGroupCandidates = {};

  RTCPeerConnection? _directPeer;
  MediaStream? _localStream;
  String? _directCode;
  int? _roomId;
  bool _disposed = false;
  bool _ending = false;
  bool _muted = false;
  bool _started = false;
  bool _sessionDisposed = false;
  bool _notifyQueued = false;
  bool _directRemoteAnswered = false;
  String _status = 'Hazırlanıyor';
  String? _error;

  String get status => _status;
  String? get error => _error;
  bool get muted => _muted;
  bool get started => _started;
  String? get directCode => _directCode;
  int? get roomId => _roomId;
  List<VoiceRoomParticipant> get participants =>
      _participants.values.toList(growable: false);
  List<RTCVideoRenderer> get remoteRenderers =>
      _remoteRenderers.values.toList(growable: false);
  double volumeFor(String coreCode) => _volumes[coreCode] ?? 1;

  Future<void> startDirect(AppUser peer) async {
    if (_started) return;
    _started = true;
    _sessionDisposed = false;
    _directRemoteAnswered = false;
    _directCode = peer.coreCode;
    _participants[peer.coreCode] = VoiceRoomParticipant(
      coreCode: peer.coreCode,
      name: peer.shownName,
    );
    _status = 'Mikrofon hazırlanıyor';
    _notify();
    try {
      await VoiceBackgroundService.start();
      await _ensureLocalStream();
      _directPeer = await _createPeer(
        remoteCode: peer.coreCode,
        onCandidate: (candidate) =>
            _sendOrQueueDirectCandidate(peer.coreCode, candidate),
      );
      _subscriptions.add(
        realtime.directSignals.listen((signal) => _handleDirectSignal(signal)),
      );
      final offer = await _directPeer!.createOffer(_offerOptions);
      await _directPeer!.setLocalDescription(offer);
      await realtime.callUser(peer.coreCode, _encodeDescription(offer));
      _status = 'Arama gönderildi';
      _notify();
    } catch (error) {
      _setError(error);
      await disposeSession();
    }
  }

  Future<void> answerDirect(DirectCallSignal signal) async {
    if (_started) return;
    _started = true;
    _sessionDisposed = false;
    _directRemoteAnswered = true;
    _directCode = signal.peerCode;
    _participants[signal.peerCode] = VoiceRoomParticipant(
      coreCode: signal.peerCode,
      name: signal.peerName ?? signal.peerCode,
    );
    _status = 'Arama cevaplanıyor';
    _notify();
    try {
      await VoiceBackgroundService.start();
      await _ensureLocalStream();
      _directPeer = await _createPeer(
        remoteCode: signal.peerCode,
        onCandidate: (candidate) => realtime.sendIceCandidate(
          signal.peerCode,
          _encodeCandidate(candidate),
        ),
      );
      _subscriptions.add(
        realtime.directSignals.listen(
          (incoming) => _handleDirectSignal(incoming),
        ),
      );
      final payload = _requirePayload(
        signal.payload,
        'Gelen arama verisi eksik.',
      );
      await _directPeer!.setRemoteDescription(
        _decodeDescription(payload, fallbackType: 'offer'),
      );
      await _flushDirectCandidates();
      final answer = await _directPeer!.createAnswer(_offerOptions);
      await _directPeer!.setLocalDescription(answer);
      await realtime.answerCall(signal.peerCode, _encodeDescription(answer));
      _status = 'Bağlantı kuruldu';
      _notify();
    } catch (error) {
      _setError(error);
      await disposeSession();
    }
  }

  Future<void> joinGroupRoom(int roomId) async {
    if (_started) return;
    _started = true;
    _sessionDisposed = false;
    _roomId = roomId;
    _status = 'Sesli odaya katılıyor';
    _notify();
    try {
      await VoiceBackgroundService.start();
      await _ensureLocalStream();
      _subscriptions.add(
        realtime.groupRoomEvents.listen((event) => _handleRoomEvent(event)),
      );
      _subscriptions.add(
        realtime.groupSignals.listen((signal) => _handleGroupSignal(signal)),
      );
      await realtime.joinGroupRoom(roomId);
      _status = 'Sesli odadasın';
      _notify();
    } catch (error) {
      _setError(error);
      await disposeSession();
    }
  }

  Future<void> toggleMute() async {
    try {
      _muted = !_muted;
      for (final track
          in _localStream?.getAudioTracks() ?? const <MediaStreamTrack>[]) {
        track.enabled = !_muted;
      }
      _notify();
    } catch (error) {
      _setError(error);
    }
  }

  Future<void> setParticipantVolume(String coreCode, double value) async {
    final next = value.clamp(0.0, 1.0).toDouble();
    _volumes[coreCode] = next;
    await _applyRemoteVolume(coreCode);
    _notify();
  }

  Future<void> end() async {
    if (_ending) return;
    _ending = true;
    final directCode = _directCode;
    final roomId = _roomId;
    try {
      if (directCode != null) await realtime.endCall(directCode);
      if (roomId != null) await realtime.leaveGroupRoom(roomId);
    } catch (error) {
      debugPrint('Voice session end signal skipped: $error');
    } finally {
      await disposeSession();
      _ending = false;
    }
  }

  Future<void> disposeSession() async {
    if (_sessionDisposed) return;
    if (!_started &&
        _localStream == null &&
        _directPeer == null &&
        _groupPeers.isEmpty &&
        _subscriptions.isEmpty) {
      _sessionDisposed = true;
      return;
    }
    _sessionDisposed = true;
    _started = false;
    for (final subscription in _subscriptions.toList()) {
      try {
        await subscription.cancel();
      } catch (error) {
        debugPrint('Voice subscription cancel skipped: $error');
      }
    }
    _subscriptions.clear();
    try {
      await _directPeer?.close();
    } catch (error) {
      debugPrint('Direct peer close skipped: $error');
    }
    _directPeer = null;
    for (final peer in _groupPeers.values) {
      try {
        await peer.close();
      } catch (error) {
        debugPrint('Group peer close skipped: $error');
      }
    }
    _groupPeers.clear();
    _pendingDirectLocalCandidates.clear();
    _pendingDirectCandidates.clear();
    _pendingGroupCandidates.clear();
    _directRemoteAnswered = false;
    for (final renderer in _remoteRenderers.values) {
      try {
        renderer.srcObject = null;
        await renderer.dispose();
      } catch (error) {
        debugPrint('Remote renderer dispose skipped: $error');
      }
    }
    _remoteRenderers.clear();
    _remoteStreams.clear();
    for (final track
        in _localStream?.getTracks() ?? const <MediaStreamTrack>[]) {
      try {
        await track.stop();
      } catch (error) {
        debugPrint('Media track stop skipped: $error');
      }
    }
    try {
      await _localStream?.dispose();
    } catch (error) {
      debugPrint('Local stream dispose skipped: $error');
    }
    await VoiceBackgroundService.stop();
    _localStream = null;
    _participants.clear();
    _volumes.clear();
  }

  Future<void> ensureMicrophoneActive() async {
    try {
      for (final track
          in _localStream?.getAudioTracks() ?? const <MediaStreamTrack>[]) {
        track.enabled = !_muted;
      }
      if (_localStream != null) {
        await VoiceBackgroundService.start();
      }
    } catch (error) {
      debugPrint('Microphone resume skipped: $error');
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(disposeSession());
    super.dispose();
  }

  Future<void> _ensureLocalStream() async {
    if (_localStream != null) return;
    if (!_voiceSupported) {
      throw ApiException('Sesli arama bu platformda desteklenmiyor.');
    }
    try {
      try {
        _localStream = await navigator.mediaDevices.getUserMedia({
          'audio': {
            'echoCancellation': true,
            'noiseSuppression': true,
            'autoGainControl': true,
          },
          'video': false,
        });
      } catch (firstError) {
        debugPrint('Advanced microphone constraints skipped: $firstError');
        _localStream = await navigator.mediaDevices.getUserMedia({
          'audio': true,
          'video': false,
        });
      }
      try {
        await Helper.setSpeakerphoneOn(true);
      } catch (error) {
        debugPrint('Speakerphone setup skipped: $error');
      }
    } catch (error) {
      _localStream = null;
      throw ApiException(
        'Mikrofon açılamadı. Uygulama mikrofon iznini kontrol et.',
      );
    }
  }

  Future<RTCPeerConnection> _createPeer({
    required String remoteCode,
    required Future<void> Function(RTCIceCandidate candidate) onCandidate,
  }) async {
    final stream = _localStream;
    if (stream == null) throw ApiException('Mikrofon hazır değil.');
    late final RTCPeerConnection peer;
    try {
      peer = await createPeerConnection(_rtcConfig, _rtcConstraints);
    } catch (error) {
      throw ApiException(
        'Ses bağlantısı başlatılamadı. WebRTC desteğini kontrol et.',
      );
    }
    var trackAdded = false;
    for (final track in stream.getTracks()) {
      try {
        await peer.addTrack(track, stream);
        trackAdded = true;
      } catch (error) {
        debugPrint('Media track add skipped: $error');
      }
    }
    if (!trackAdded) {
      try {
        await peer.close();
      } catch (error) {
        debugPrint('Empty peer close skipped: $error');
      }
      throw ApiException('Mikrofon sesi aramaya eklenemedi.');
    }
    peer.onIceCandidate = (candidate) {
      if ((candidate.candidate ?? '').isEmpty) return;
      unawaited(
        onCandidate(candidate).catchError(
          (Object error) => debugPrint('ICE candidate send skipped: $error'),
        ),
      );
    };
    peer.onTrack = (event) {
      unawaited(_attachRemoteStream(remoteCode, event));
      _status = 'Ses bağlantısı aktif';
      _notify();
    };
    return peer;
  }

  Future<void> _handleDirectSignal(DirectCallSignal signal) async {
    if (signal.peerCode != _directCode) return;
    try {
      if (signal.isAnswered && signal.payload != null) {
        await _directPeer?.setRemoteDescription(
          _decodeDescription(signal.payload, fallbackType: 'answer'),
        );
        await _flushDirectCandidates();
        _directRemoteAnswered = true;
        await _flushDirectLocalCandidates(signal.peerCode);
        _status = 'Bağlantı kuruldu';
      } else if (signal.isCandidate && signal.payload != null) {
        await _addDirectCandidate(_decodeCandidate(signal.payload!));
      } else if (signal.isRejected) {
        _status = 'Arama reddedildi';
      } else if (signal.isEnded) {
        _status = 'Arama sonlandı';
        await disposeSession();
      }
      _notify();
    } catch (error) {
      _setError(error);
    }
  }

  Future<void> _handleRoomEvent(GroupVoiceRoomEvent event) async {
    if (event.roomId != _roomId) return;
    try {
      if (event.type == GroupVoiceRoomEventType.participants) {
        for (final participant in event.participants) {
          await _connectToParticipant(participant, createOffer: true);
        }
      } else if (event.type == GroupVoiceRoomEventType.participantJoined) {
        final participant = event.participant;
        if (participant != null) {
          _participants[participant.coreCode] = participant;
          _status = '${participant.name} odaya katıldı';
          await _connectToParticipant(participant, createOffer: false);
        }
      } else if (event.type == GroupVoiceRoomEventType.participantLeft) {
        final code = event.coreCode;
        if (code != null) {
          _participants.remove(code);
          try {
            await _groupPeers.remove(code)?.close();
          } catch (error) {
            debugPrint('Participant peer close skipped: $error');
          }
        }
      } else if (event.type == GroupVoiceRoomEventType.joined) {
        _status = 'Sesli odadasın';
      }
      _notify();
    } catch (error) {
      _setError(error);
    }
  }

  Future<void> _handleGroupSignal(GroupVoiceSignal signal) async {
    if (signal.roomId != _roomId || signal.senderCode.isEmpty) return;
    try {
      final participant = VoiceRoomParticipant(
        coreCode: signal.senderCode,
        name: signal.senderName ?? signal.senderCode,
      );
      var peer = await _connectToParticipant(participant, createOffer: false);
      if (signal.signalType == 'offer') {
        final offer = _decodeDescription(signal.payload, fallbackType: 'offer');
        try {
          await peer.setRemoteDescription(offer);
        } catch (error) {
          debugPrint('Group offer collision recovered: $error');
          try {
            await _groupPeers.remove(signal.senderCode)?.close();
          } catch (closeError) {
            debugPrint('Colliding group peer close skipped: $closeError');
          }
          peer = await _connectToParticipant(participant, createOffer: false);
          await peer.setRemoteDescription(offer);
        }
        await _flushGroupCandidates(signal.senderCode);
        final answer = await peer.createAnswer(_offerOptions);
        await peer.setLocalDescription(answer);
        await realtime.sendGroupSignal(
          roomId: signal.roomId,
          targetCode: signal.senderCode,
          signalType: 'answer',
          payload: _encodeDescription(answer),
        );
      } else if (signal.signalType == 'answer') {
        await peer.setRemoteDescription(
          _decodeDescription(signal.payload, fallbackType: 'answer'),
        );
        await _flushGroupCandidates(signal.senderCode);
      } else if (signal.signalType == 'candidate') {
        await _addGroupCandidate(
          signal.senderCode,
          _decodeCandidate(signal.payload),
        );
      }
      _notify();
    } catch (error) {
      _setError(error);
    }
  }

  Future<RTCPeerConnection> _connectToParticipant(
    VoiceRoomParticipant participant, {
    required bool createOffer,
  }) async {
    final existing = _groupPeers[participant.coreCode];
    if (existing != null) return existing;
    _participants[participant.coreCode] = participant;
    final roomId = _roomId;
    if (roomId == null) throw ApiException('Sesli oda bulunamadı.');
    final peer = await _createPeer(
      remoteCode: participant.coreCode,
      onCandidate: (candidate) => realtime.sendGroupSignal(
        roomId: roomId,
        targetCode: participant.coreCode,
        signalType: 'candidate',
        payload: _encodeCandidate(candidate),
      ),
    );
    _groupPeers[participant.coreCode] = peer;
    if (createOffer) {
      try {
        final offer = await peer.createOffer(_offerOptions);
        await peer.setLocalDescription(offer);
        await realtime.sendGroupSignal(
          roomId: roomId,
          targetCode: participant.coreCode,
          signalType: 'offer',
          payload: _encodeDescription(offer),
        );
      } catch (error) {
        _groupPeers.remove(participant.coreCode);
        try {
          await peer.close();
        } catch (closeError) {
          debugPrint('Failed group peer close skipped: $closeError');
        }
        rethrow;
      }
    }
    return peer;
  }

  Future<void> _attachRemoteStream(String coreCode, dynamic event) async {
    try {
      MediaStream? stream;
      try {
        final streams = event.streams;
        if (streams is List && streams.isNotEmpty) {
          final first = streams.first;
          if (first is MediaStream) stream = first;
        }
      } catch (error) {
        debugPrint('Remote stream read skipped: $error');
      }
      if (stream == null) return;
      _remoteStreams[coreCode] = stream;
      var renderer = _remoteRenderers[coreCode];
      if (renderer == null) {
        renderer = RTCVideoRenderer();
        await renderer.initialize();
        if (_disposed || _sessionDisposed) {
          await renderer.dispose();
          return;
        }
        _remoteRenderers[coreCode] = renderer;
      }
      renderer.srcObject = stream;
      await _applyRemoteVolume(coreCode);
      _notify();
    } catch (error) {
      debugPrint('Remote audio attach skipped: $error');
    }
  }

  Future<void> _applyRemoteVolume(String coreCode) async {
    final value = (_volumes[coreCode] ?? 1).clamp(0.0, 1.0).toDouble();
    final renderer = _remoteRenderers[coreCode];
    final stream = _remoteStreams[coreCode];
    try {
      for (final track
          in stream?.getAudioTracks() ?? const <MediaStreamTrack>[]) {
        track.enabled = value > 0.01;
      }
    } catch (error) {
      debugPrint('Remote audio track volume fallback skipped: $error');
    }
    if (renderer == null) return;
    try {
      (renderer as dynamic).muted = value <= 0.01;
    } catch (error) {
      debugPrint('Remote renderer mute skipped: $error');
    }
    try {
      await (renderer as dynamic).setVolume(value);
    } catch (error) {
      debugPrint('Remote renderer volume skipped: $error');
    }
  }

  Future<void> _sendOrQueueDirectCandidate(
    String peerCode,
    RTCIceCandidate candidate,
  ) async {
    if (!_directRemoteAnswered) {
      _pendingDirectLocalCandidates.add(candidate);
      return;
    }
    await realtime.sendIceCandidate(peerCode, _encodeCandidate(candidate));
  }

  Future<void> _flushDirectLocalCandidates(String peerCode) async {
    if (_pendingDirectLocalCandidates.isEmpty) return;
    final candidates = List<RTCIceCandidate>.from(
      _pendingDirectLocalCandidates,
    );
    _pendingDirectLocalCandidates.clear();
    for (final candidate in candidates) {
      try {
        await realtime.sendIceCandidate(peerCode, _encodeCandidate(candidate));
      } catch (error) {
        debugPrint('Direct local ICE candidate send skipped: $error');
      }
    }
  }

  Future<void> _addDirectCandidate(RTCIceCandidate candidate) async {
    final peer = _directPeer;
    if (peer == null) {
      _pendingDirectCandidates.add(candidate);
      return;
    }
    try {
      await peer.addCandidate(candidate);
    } catch (error) {
      debugPrint('Direct ICE candidate queued: $error');
      _pendingDirectCandidates.add(candidate);
    }
  }

  Future<void> _flushDirectCandidates() async {
    final peer = _directPeer;
    if (peer == null || _pendingDirectCandidates.isEmpty) return;
    final candidates = List<RTCIceCandidate>.from(_pendingDirectCandidates);
    _pendingDirectCandidates.clear();
    for (final candidate in candidates) {
      try {
        await peer.addCandidate(candidate);
      } catch (error) {
        debugPrint('Direct ICE candidate flush skipped: $error');
      }
    }
  }

  Future<void> _addGroupCandidate(
    String code,
    RTCIceCandidate candidate,
  ) async {
    final peer = _groupPeers[code];
    if (peer == null) {
      _pendingGroupCandidates.putIfAbsent(code, () => []).add(candidate);
      return;
    }
    try {
      await peer.addCandidate(candidate);
    } catch (error) {
      debugPrint('Group ICE candidate queued: $error');
      _pendingGroupCandidates.putIfAbsent(code, () => []).add(candidate);
    }
  }

  Future<void> _flushGroupCandidates(String code) async {
    final peer = _groupPeers[code];
    final candidates = _pendingGroupCandidates.remove(code);
    if (peer == null || candidates == null || candidates.isEmpty) return;
    for (final candidate in candidates) {
      try {
        await peer.addCandidate(candidate);
      } catch (error) {
        debugPrint('Group ICE candidate flush skipped: $error');
      }
    }
  }

  void _setError(Object error) {
    _error = error is ApiException ? error.message : error.toString();
    _status = 'Bağlantı kurulamadı';
    _notify();
  }

  void _notify() {
    if (_disposed) return;
    final scheduler = SchedulerBinding.instance;
    if (scheduler.schedulerPhase == SchedulerPhase.idle) {
      notifyListeners();
      return;
    }
    if (_notifyQueued) return;
    _notifyQueued = true;
    scheduler.addPostFrameCallback((_) {
      _notifyQueued = false;
      if (!_disposed) notifyListeners();
    });
    scheduler.scheduleFrame();
  }
}

String _requirePayload(String? payload, String message) {
  if ((payload ?? '').isEmpty) throw ApiException(message);
  return payload!;
}

const Map<String, dynamic> _rtcConfig = {
  'iceServers': [
    {'urls': 'stun:stun.l.google.com:19302'},
    {'urls': 'stun:stun1.l.google.com:19302'},
  ],
  'sdpSemantics': 'unified-plan',
};

const Map<String, dynamic> _rtcConstraints = {
  'mandatory': <String, dynamic>{},
  'optional': <dynamic>[],
};

const Map<String, dynamic> _offerOptions = {
  'offerToReceiveAudio': true,
  'offerToReceiveVideo': false,
};

String _encodeDescription(RTCSessionDescription description) =>
    jsonEncode({'type': description.type, 'sdp': description.sdp});

RTCSessionDescription _decodeDescription(
  String? payload, {
  required String fallbackType,
}) {
  final map = _decodePayload(payload);
  return RTCSessionDescription(
    stringOf(pick(map, 'sdp')) ?? payload ?? '',
    stringOf(pick(map, 'type')) ?? fallbackType,
  );
}

String _encodeCandidate(RTCIceCandidate candidate) => jsonEncode({
  'candidate': candidate.candidate,
  'sdpMid': candidate.sdpMid,
  'sdpMLineIndex': candidate.sdpMLineIndex,
});

RTCIceCandidate _decodeCandidate(String payload) {
  final map = _decodePayload(payload);
  return RTCIceCandidate(
    stringOf(pick(map, 'candidate')) ?? payload,
    stringOf(pick(map, 'sdpMid')),
    intOf(pick(map, 'sdpMLineIndex'), 0),
  );
}

JsonMap _decodePayload(String? payload) {
  if ((payload ?? '').isEmpty) return <String, dynamic>{};
  try {
    final decoded = jsonDecode(payload!);
    return asMap(decoded);
  } catch (_) {
    return <String, dynamic>{};
  }
}

bool get _voiceSupported =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.linux ||
        defaultTargetPlatform == TargetPlatform.windows);
