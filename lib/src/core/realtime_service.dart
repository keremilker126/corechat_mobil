import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:signalr_core/signalr_core.dart';

import 'api_client.dart';
import 'models.dart';

class RealtimeService {
  RealtimeService(this._api);
  final CoreChatApi _api;
  final StreamController<RealtimeMessageChange> _changes =
      StreamController.broadcast();
  final StreamController<DirectCallSignal> _directSignals =
      StreamController.broadcast();
  final StreamController<GroupVoiceRoomEvent> _groupRoomEvents =
      StreamController.broadcast();
  final StreamController<GroupVoiceSignal> _groupSignals =
      StreamController.broadcast();
  final ValueNotifier<bool> connected = ValueNotifier(false);
  HubConnection? _connection;
  Timer? _retryTimer;
  bool _starting = false;
  bool _disposed = false;
  Stream<RealtimeMessageChange> get changes => _changes.stream;
  Stream<DirectCallSignal> get directSignals => _directSignals.stream;
  Stream<GroupVoiceRoomEvent> get groupRoomEvents => _groupRoomEvents.stream;
  Stream<GroupVoiceSignal> get groupSignals => _groupSignals.stream;
  Future<void> start() async {
    if (_disposed || _starting || !_api.hasSession) return;
    if (_connection?.state == HubConnectionState.connected) return;
    _starting = true;
    try {
      final config = await _api.realtimeConfig();
      final connection = HubConnectionBuilder()
          .withUrl(
            _hubUrlWithPlatform(config.hubUrl),
            HttpConnectionOptions(
              accessTokenFactory: _api.validAccessToken,
              withCredentials: true,
            ),
          )
          .build();
      connection.on('NewMessageNotification', _handleNewMessage);
      connection.on('DeviceNotificationRequested', _handleDeviceNotification);
      connection.on('RefreshRequested', _handleRefresh);
      connection.on('IncomingCall', (args) => _handleDirectCallEvent('IncomingCall', args));
      connection.on('CallAnswered', (args) => _handleDirectCallEvent('CallAnswered', args));
      connection.on('IceCandidate', (args) => _handleDirectCallEvent('IceCandidate', args));
      connection.on('CallRejected', (args) => _handleDirectCallEvent('CallRejected', args));
      connection.on('CallEnded', (args) => _handleDirectCallEvent('CallEnded', args));
      connection.on('GroupRoomInvitation', _handleGroupRoomInvitation);
      connection.on('GroupRoomJoined', _handleGroupRoomJoined);
      connection.on('GroupRoomParticipants', _handleGroupRoomParticipants);
      connection.on('GroupParticipantJoined', _handleGroupParticipantJoined);
      connection.on('GroupParticipantLeft', _handleGroupParticipantLeft);
      connection.on('GroupSignal', _handleGroupSignal);
      connection.onclose((_) {
        connected.value = false;
        _scheduleRetry();
      });
      _connection = connection;
      await connection.start();
      connected.value = true;
    } catch (error) {
      debugPrint('Realtime start failed: $error');
      connected.value = false;
      _scheduleRetry();
    } finally {
      _starting = false;
    }
  }

  Future<void> stop() async {
    _retryTimer?.cancel();
    _retryTimer = null;
    connected.value = false;
    final connection = _connection;
    _connection = null;
    if (connection != null) {
      try {
        await connection.stop();
      } catch (_) {}
    }
  }

  Future<void> callUser(String receiverCode, String offer) =>
      _invoke('CallUser', [receiverCode, offer]);

  Future<void> answerCall(String callerCode, String answer) =>
      _invoke('AnswerCall', [callerCode, answer]);

  Future<void> sendIceCandidate(String otherCode, String candidate) =>
      _invoke('SendIceCandidate', [otherCode, candidate]);

  Future<void> rejectCall(String otherCode) =>
      _invoke('RejectCall', [otherCode]);

  Future<void> endCall(String otherCode) => _invoke('EndCall', [otherCode]);

  Future<void> joinGroupRoom(int roomId) => _invoke('JoinGroupRoom', [roomId]);

  Future<void> leaveGroupRoom(int roomId) =>
      _invoke('LeaveGroupRoom', [roomId]);

  Future<void> sendGroupSignal({
    required int roomId,
    required String targetCode,
    required String signalType,
    required String payload,
  }) =>
      _invoke('SendGroupSignal', [roomId, targetCode, signalType, payload]);

  Future<void> dispose() async {
    _disposed = true;
    await stop();
    await _changes.close();
    await _directSignals.close();
    await _groupRoomEvents.close();
    await _groupSignals.close();
    connected.dispose();
  }

  void _handleNewMessage(List<Object?>? args) {
    final payload = args?.isNotEmpty == true ? args!.first : null;
    _emit(
      RealtimeMessageChange.fromJson(payload, eventType: 'message.created'),
    );
  }

  void _handleDeviceNotification(List<Object?>? args) {
    final payload = args?.isNotEmpty == true ? args!.first : null;
    _emit(RealtimeMessageChange.fromJson(payload));
  }

  void _handleRefresh(List<Object?>? args) {
    final payload = args?.isNotEmpty == true ? args!.first : null;
    _emit(RealtimeMessageChange.fromJson(payload));
  }

  void _handleDirectCallEvent(String eventName, List<Object?>? args) {
    final signal = DirectCallSignal.fromArgs(eventName, args);
    if (!_directSignals.isClosed) _directSignals.add(signal);
    if (signal.isCandidate) return;
    _emit(
      RealtimeMessageChange(
        eventType: 'call',
        changeId:
            '$eventName:${signal.peerCode}:${signal.payload?.hashCode ?? ''}',
        conversationKind: 'direct',
        senderCode: signal.peerCode,
        senderName: signal.peerName,
        notificationTitle: signal.peerName ?? 'CoreChat',
        notificationBody: signal.notificationBody,
      ),
    );
  }

  void _handleGroupRoomInvitation(List<Object?>? args) {
    final event = GroupVoiceRoomEvent.invitation(
      roomId: _intArg(args, 0),
      groupId: _intArg(args, 1),
      groupName: _stringArg(args, 2),
      roomName: _stringArg(args, 3),
      actorName: _stringArg(args, 4),
    );
    if (!_groupRoomEvents.isClosed) _groupRoomEvents.add(event);
    _emit(
      RealtimeMessageChange(
        eventType: 'call',
        changeId: 'room-invite:${event.roomId}:${event.groupId}',
        conversationKind: 'group',
        groupId: event.groupId,
        notificationTitle: event.groupName ?? 'CoreChat',
        notificationBody:
            '${event.actorName ?? 'Bir kullanıcı'} seni ${event.roomName ?? 'sesli oda'} odasına davet etti.',
      ),
    );
  }

  void _handleGroupRoomJoined(List<Object?>? args) {
    _addGroupRoomEvent(
      GroupVoiceRoomEvent.joined(
        roomId: _intArg(args, 0),
        roomName: _stringArg(args, 1),
      ),
    );
  }

  void _handleGroupRoomParticipants(List<Object?>? args) {
    final rawParticipants = _arg(args, 1);
    final participants = rawParticipants is Iterable
        ? rawParticipants.map(VoiceRoomParticipant.fromJson).toList()
        : const <VoiceRoomParticipant>[];
    _addGroupRoomEvent(
      GroupVoiceRoomEvent.participants(
        roomId: _intArg(args, 0),
        participants: participants,
      ),
    );
  }

  void _handleGroupParticipantJoined(List<Object?>? args) {
    _addGroupRoomEvent(
      GroupVoiceRoomEvent.participantJoined(
        roomId: _intArg(args, 0),
        participant: VoiceRoomParticipant(
          coreCode: _stringArg(args, 1) ?? '',
          name: _stringArg(args, 2) ?? _stringArg(args, 1) ?? '',
        ),
      ),
    );
  }

  void _handleGroupParticipantLeft(List<Object?>? args) {
    _addGroupRoomEvent(
      GroupVoiceRoomEvent.participantLeft(
        roomId: _intArg(args, 0),
        coreCode: _stringArg(args, 1) ?? '',
      ),
    );
  }

  void _handleGroupSignal(List<Object?>? args) {
    final signal = GroupVoiceSignal(
      roomId: _intArg(args, 0),
      senderCode: _stringArg(args, 1) ?? '',
      senderName: _stringArg(args, 2),
      signalType: _stringArg(args, 3) ?? '',
      payload: _stringArg(args, 4) ?? '',
    );
    if (!_groupSignals.isClosed) _groupSignals.add(signal);
  }

  void _addGroupRoomEvent(GroupVoiceRoomEvent event) {
    if (!_groupRoomEvents.isClosed) _groupRoomEvents.add(event);
  }

  void _emit(RealtimeMessageChange change) {
    if (!_changes.isClosed) _changes.add(change);
  }

  Future<void> _invoke(String method, List<Object> args) async {
    final connection = await _readyConnection();
    try {
      await connection.invoke(method, args: args);
    } catch (error) {
      debugPrint('Realtime invoke $method failed: $error');
      throw ApiException(error.toString());
    }
  }

  Future<HubConnection> _readyConnection() async {
    if (_disposed) {
      throw ApiException('Gerçek zamanlı bağlantı kapalı.');
    }
    if (!_api.hasSession) {
      throw ApiException('Oturum bulunamadı. Lütfen tekrar giriş yap.');
    }
    await start();
    var connection = _connection;
    for (var i = 0; i < 20; i++) {
      if (connection?.state == HubConnectionState.connected) break;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      connection = _connection;
    }
    if (connection == null ||
        connection.state != HubConnectionState.connected) {
      throw ApiException('Gerçek zamanlı bağlantı hazır değil.');
    }
    return connection;
  }

  Object? _arg(List<Object?>? args, int index) =>
      args != null && args.length > index ? args[index] : null;

  String? _stringArg(List<Object?>? args, int index) =>
      _arg(args, index)?.toString();

  int _intArg(List<Object?>? args, int index) {
    final value = _arg(args, index);
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  void _scheduleRetry() {
    if (_disposed || !_api.hasSession || _retryTimer?.isActive == true) return;
    _retryTimer = Timer(const Duration(seconds: 5), start);
  }

  String _hubUrlWithPlatform(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return url;
    return uri
        .replace(
          queryParameters: {
            ...uri.queryParameters,
            'clientPlatform': coreChatDevicePlatform,
          },
        )
        .toString();
  }
}

class DirectCallSignal {
  const DirectCallSignal({
    required this.eventName,
    required this.peerCode,
    this.peerName,
    this.payload,
  });

  final String eventName;
  final String peerCode;
  final String? peerName;
  final String? payload;

  bool get isIncoming => eventName == 'IncomingCall';
  bool get isAnswered => eventName == 'CallAnswered';
  bool get isCandidate => eventName == 'IceCandidate';
  bool get isRejected => eventName == 'CallRejected';
  bool get isEnded => eventName == 'CallEnded';

  String get notificationBody {
    if (isIncoming) return 'Sesli arama geliyor.';
    if (isAnswered) return 'Arama cevaplandı.';
    if (isRejected) return 'Arama reddedildi.';
    if (isEnded) return 'Arama sonlandı.';
    return 'Arama bağlantısı güncellendi.';
  }

  factory DirectCallSignal.fromArgs(String eventName, List<Object?>? args) {
    final first = args?.isNotEmpty == true ? args!.first?.toString() : '';
    if (eventName == 'IncomingCall') {
      return DirectCallSignal(
        eventName: eventName,
        peerCode: first ?? '',
        peerName: args != null && args.length > 1 ? args[1]?.toString() : null,
        payload: args != null && args.length > 2 ? args[2]?.toString() : null,
      );
    }
    return DirectCallSignal(
      eventName: eventName,
      peerCode: first ?? '',
      payload: args != null && args.length > 1 ? args[1]?.toString() : null,
    );
  }
}

class VoiceRoomParticipant {
  const VoiceRoomParticipant({required this.coreCode, required this.name});

  final String coreCode;
  final String name;

  factory VoiceRoomParticipant.fromJson(dynamic value) {
    final map = asMap(value);
    final coreCode = stringOf(pick(map, 'coreCode', 'CoreCode')) ?? '';
    return VoiceRoomParticipant(
      coreCode: coreCode,
      name: stringOf(pick(map, 'name', 'Name')) ?? coreCode,
    );
  }
}

enum GroupVoiceRoomEventType {
  joined,
  participants,
  participantJoined,
  participantLeft,
  invitation,
}

class GroupVoiceRoomEvent {
  const GroupVoiceRoomEvent({
    required this.type,
    required this.roomId,
    this.groupId,
    this.groupName,
    this.roomName,
    this.actorName,
    this.participant,
    this.participants = const <VoiceRoomParticipant>[],
    this.coreCode,
  });

  final GroupVoiceRoomEventType type;
  final int roomId;
  final int? groupId;
  final String? groupName;
  final String? roomName;
  final String? actorName;
  final VoiceRoomParticipant? participant;
  final List<VoiceRoomParticipant> participants;
  final String? coreCode;

  factory GroupVoiceRoomEvent.joined({required int roomId, String? roomName}) =>
      GroupVoiceRoomEvent(
        type: GroupVoiceRoomEventType.joined,
        roomId: roomId,
        roomName: roomName,
      );

  factory GroupVoiceRoomEvent.participants({
    required int roomId,
    required List<VoiceRoomParticipant> participants,
  }) =>
      GroupVoiceRoomEvent(
        type: GroupVoiceRoomEventType.participants,
        roomId: roomId,
        participants: participants,
      );

  factory GroupVoiceRoomEvent.participantJoined({
    required int roomId,
    required VoiceRoomParticipant participant,
  }) =>
      GroupVoiceRoomEvent(
        type: GroupVoiceRoomEventType.participantJoined,
        roomId: roomId,
        participant: participant,
      );

  factory GroupVoiceRoomEvent.participantLeft({
    required int roomId,
    required String coreCode,
  }) =>
      GroupVoiceRoomEvent(
        type: GroupVoiceRoomEventType.participantLeft,
        roomId: roomId,
        coreCode: coreCode,
      );

  factory GroupVoiceRoomEvent.invitation({
    required int roomId,
    int? groupId,
    String? groupName,
    String? roomName,
    String? actorName,
  }) =>
      GroupVoiceRoomEvent(
        type: GroupVoiceRoomEventType.invitation,
        roomId: roomId,
        groupId: groupId,
        groupName: groupName,
        roomName: roomName,
        actorName: actorName,
      );
}

class GroupVoiceSignal {
  const GroupVoiceSignal({
    required this.roomId,
    required this.senderCode,
    this.senderName,
    required this.signalType,
    required this.payload,
  });

  final int roomId;
  final String senderCode;
  final String? senderName;
  final String signalType;
  final String payload;
}
