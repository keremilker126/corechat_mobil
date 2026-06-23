import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import 'api_client.dart';
import 'models.dart';
import 'notification_service.dart';
import 'realtime_service.dart';
import 'voice_call_service.dart';

class CoreChatController extends ChangeNotifier {
  CoreChatController({
    required this.api,
    required this.notifications,
    required this.realtime,
  });
  final CoreChatApi api;
  final NotificationService notifications;
  final RealtimeService realtime;
  AppUser? user;
  ChatDashboard dashboard = ChatDashboard.empty();
  bool booting = true;
  bool busy = false;
  String? error;
  String? activeDirectCode;
  int? activeGroupId;
  StreamSubscription<RealtimeMessageChange>? _realtimeSub;
  StreamSubscription<GroupVoiceRoomEvent>? _roomEventsSub;
  bool _refreshingDashboard = false;
  bool _disposed = false;
  bool _notifyQueued = false;
  bool _startingVoiceCall = false;
  VoiceCallSession? voiceCall;
  String? voiceCallTitle;
  String? voiceCallSubtitle;
  int? voiceCallRoomId;
  final Map<int, List<VoiceRoomParticipant>> voiceRoomParticipants = {};
  final Set<String> _recentNotificationKeys = <String>{};
  final List<String> _recentNotificationOrder = <String>[];

  bool get signedIn => user != null && api.hasSession;
  bool get hasActiveVoiceCall => voiceCall != null;
  Stream<RealtimeMessageChange> get realtimeChanges => realtime.changes;
  List<VoiceRoomParticipant> participantsForVoiceRoom(int roomId) =>
      List.unmodifiable(
        voiceRoomParticipants[roomId] ?? const <VoiceRoomParticipant>[],
      );

  Future<void> bootstrap() async {
    booting = true;
    _notifySafely();
    try {
      await api.loadSession();
      await notifications.init();
      _realtimeSub = realtime.changes.listen(_handleRealtime, onError: (_) {});
      _roomEventsSub = realtime.groupRoomEvents.listen(
        _handleVoiceRoomEvent,
        onError: (_) {},
      );
    } catch (ex) {
      error = _message(ex);
      booting = false;
      _notifySafely();
      return;
    }
    if (api.hasSession) {
      user = api.currentUser;
      if (user != null) {
        booting = false;
        _notifySafely();
        unawaited(realtime.start());
        unawaited(_syncRestoredSession());
        return;
      }
      try {
        user = await api.me();
        unawaited(_registerNotificationDevice());
        await refreshDashboard(silent: true);
        unawaited(realtime.start());
      } catch (ex) {
        if (ex is ApiException && ex.isUnauthorized) {
          await api.clearSession();
          user = null;
        } else if (user != null) {
          unawaited(realtime.start());
        }
        error = _message(ex);
      }
    }
    booting = false;
    _notifySafely();
  }

  Future<void> _syncRestoredSession() async {
    try {
      user = await api.me();
      _notifySafely();
      unawaited(_registerNotificationDevice());
      await refreshDashboard(silent: true);
      unawaited(realtime.start());
    } catch (ex) {
      if (ex is ApiException && ex.isUnauthorized) {
        await api.clearSession();
        user = null;
        dashboard = ChatDashboard.empty();
      } else if (user != null) {
        unawaited(realtime.start());
      }
      error = _message(ex);
      _notifySafely();
    }
  }

  Future<void> login({
    required String email,
    required String password,
    required String securityCode,
    String? botToken,
  }) async {
    await runBusy(() async {
      final result = await api.login(
        email: email,
        password: password,
        securityCode: securityCode,
        botToken: botToken,
      );
      user = result.data;
      unawaited(_registerNotificationDevice());
      await refreshDashboard(silent: true);
      unawaited(realtime.start());
    });
  }

  Future<void> logout() async {
    await runBusy(() async {
      await endActiveVoiceCall();
      await realtime.stop();
      await api.logout();
      user = null;
      dashboard = ChatDashboard.empty();
      activeDirectCode = null;
      activeGroupId = null;
      voiceRoomParticipants.clear();
    });
  }

  Future<void> refreshMe() async {
    try {
      user = await api.me();
      _notifySafely();
    } catch (ex) {
      error = _message(ex);
      _notifySafely();
    }
  }

  Future<void> refreshDashboard({bool silent = false}) async {
    if (_refreshingDashboard) return;
    _refreshingDashboard = true;
    if (!silent) {
      busy = true;
      _notifySafely();
    }
    try {
      dashboard = await api.chats();
      error = null;
    } catch (ex) {
      error = _message(ex);
      if (ex is ApiException && ex.isUnauthorized) {
        await api.clearSession();
        user = null;
      }
    } finally {
      _refreshingDashboard = false;
      if (!silent) busy = false;
      _notifySafely();
    }
  }

  Future<void> reconnectRealtimeChannels() async {
    if (!api.hasSession || _disposed) return;
    try {
      await realtime.stop();
      await realtime.start();
    } catch (error) {
      debugPrint('Realtime channel reconnect skipped: $error');
    }
  }

  void setActiveDirect(String? code) {
    if (activeDirectCode == code && activeGroupId == null) return;
    activeDirectCode = code;
    activeGroupId = null;
  }

  void setActiveGroup(int? id) {
    if (activeGroupId == id && activeDirectCode == null) return;
    activeGroupId = id;
    activeDirectCode = null;
  }

  Future<T?> runBusy<T>(Future<T> Function() action) async {
    if (busy) return null;
    busy = true;
    error = null;
    _notifySafely();
    try {
      return await action();
    } catch (ex) {
      error = _message(ex);
      rethrow;
    } finally {
      busy = false;
      _notifySafely();
    }
  }

  Future<void> disposeAsync() async {
    await _realtimeSub?.cancel();
    await _roomEventsSub?.cancel();
    await _clearActiveVoiceCall(sendEndSignal: false);
    await realtime.dispose();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(disposeAsync());
    super.dispose();
  }

  Future<void> _handleRealtime(RealtimeMessageChange change) async {
    final isOpenDirect =
        activeDirectCode != null && change.matchesDirect(activeDirectCode!);
    final isOpenGroup =
        activeGroupId != null && change.matchesGroup(activeGroupId!);
    if (!isOpenDirect &&
        !isOpenGroup &&
        _isUserFacingNotification(change) &&
        _rememberNotification(change.notificationKey)) {
      final title =
          change.notificationTitle ??
          change.senderName ??
          change.groupName ??
          'CoreChat';
      final body =
          change.notificationBody ?? change.preview ?? 'Yeni etkinlik var.';
      unawaited(notifications.showMessage(title: title, body: body));
    }
    unawaited(refreshDashboard(silent: true));
  }

  Future<void> startDirectVoiceCall(AppUser peer) async {
    if (_startingVoiceCall) {
      throw ApiException('Arama hazırlanıyor. Lütfen bekle.');
    }
    if (voiceCall != null) {
      throw ApiException('Devam eden bir arama var. Önce onu kapat.');
    }
    _startingVoiceCall = true;
    final session = VoiceCallSession(realtime);
    _activateVoiceCall(
      session,
      title: '${peer.shownName} ile arama',
      subtitle: peer.coreCode,
    );
    try {
      await session.startDirect(peer);
      if (session.error != null) {
        throw ApiException(session.error!);
      }
    } catch (_) {
      if (voiceCall == session) {
        await _clearActiveVoiceCall(sendEndSignal: false);
      }
      rethrow;
    } finally {
      _startingVoiceCall = false;
      _notifySafely();
    }
  }

  Future<void> answerIncomingVoiceCall(DirectCallSignal signal) async {
    if (_startingVoiceCall || voiceCall != null) {
      unawaited(realtime.rejectCall(signal.peerCode));
      throw ApiException('Zaten aktif bir aramadasın.');
    }
    _startingVoiceCall = true;
    final session = VoiceCallSession(realtime);
    _activateVoiceCall(
      session,
      title: '${signal.peerName ?? signal.peerCode} arıyor',
      subtitle: signal.peerCode,
    );
    try {
      await session.answerDirect(signal);
      if (session.error != null) {
        throw ApiException(session.error!);
      }
    } catch (_) {
      if (voiceCall == session) {
        await _clearActiveVoiceCall(sendEndSignal: false);
      }
      rethrow;
    } finally {
      _startingVoiceCall = false;
      _notifySafely();
    }
  }

  Future<void> joinVoiceRoom(VoiceRoom room) async {
    if (_startingVoiceCall) {
      throw ApiException('Arama hazırlanıyor. Lütfen bekle.');
    }
    if (voiceCall != null) {
      throw ApiException('Devam eden bir arama var. Önce onu kapat.');
    }
    _startingVoiceCall = true;
    final session = VoiceCallSession(realtime);
    _activateVoiceCall(
      session,
      title: room.name,
      subtitle: 'Sesli oda',
      roomId: room.id,
    );
    try {
      await session.joinGroupRoom(room.id);
      if (session.error != null) {
        throw ApiException(session.error!);
      }
    } catch (_) {
      if (voiceCall == session) {
        await _clearActiveVoiceCall(sendEndSignal: false);
      }
      rethrow;
    } finally {
      _startingVoiceCall = false;
      _notifySafely();
    }
  }

  Future<void> endActiveVoiceCall() async {
    await _clearActiveVoiceCall(sendEndSignal: true);
  }

  void _activateVoiceCall(
    VoiceCallSession session, {
    required String title,
    required String subtitle,
    int? roomId,
  }) {
    voiceCall = session;
    voiceCallTitle = title;
    voiceCallSubtitle = subtitle;
    voiceCallRoomId = roomId;
    session.addListener(_handleVoiceCallChanged);
    _notifySafely();
  }

  void _handleVoiceCallChanged() {
    final roomId = voiceCall?.roomId ?? voiceCallRoomId;
    final participants =
        voiceCall?.participants ?? const <VoiceRoomParticipant>[];
    if (roomId != null) {
      voiceRoomParticipants[roomId] = List<VoiceRoomParticipant>.from(
        participants,
      );
    }
    _notifySafely();
  }

  Future<void> _clearActiveVoiceCall({required bool sendEndSignal}) async {
    final session = voiceCall;
    if (session == null) return;
    voiceCall = null;
    voiceCallTitle = null;
    voiceCallSubtitle = null;
    voiceCallRoomId = null;
    session.removeListener(_handleVoiceCallChanged);
    try {
      if (sendEndSignal) {
        await session.end();
      } else {
        await session.disposeSession();
      }
    } catch (error) {
      debugPrint('Voice call close skipped: $error');
    } finally {
      session.dispose();
      _notifySafely();
    }
  }

  void _handleVoiceRoomEvent(GroupVoiceRoomEvent event) {
    final current = List<VoiceRoomParticipant>.from(
      voiceRoomParticipants[event.roomId] ?? const <VoiceRoomParticipant>[],
    );
    if (event.type == GroupVoiceRoomEventType.participants) {
      voiceRoomParticipants[event.roomId] = List<VoiceRoomParticipant>.from(
        event.participants,
      );
    } else if (event.type == GroupVoiceRoomEventType.participantJoined &&
        event.participant != null) {
      final participant = event.participant!;
      current.removeWhere((item) => item.coreCode == participant.coreCode);
      current.add(participant);
      voiceRoomParticipants[event.roomId] = current;
    } else if (event.type == GroupVoiceRoomEventType.participantLeft &&
        event.coreCode != null) {
      current.removeWhere((item) => item.coreCode == event.coreCode);
      voiceRoomParticipants[event.roomId] = current;
    }
    _notifySafely();
  }

  bool _isUserFacingNotification(RealtimeMessageChange change) {
    if (change.eventType == 'refresh') return false;
    if ((change.notificationTitle ?? '').isNotEmpty ||
        (change.notificationBody ?? '').isNotEmpty) {
      return true;
    }
    return change.eventType == 'message.created' || change.eventType == 'call';
  }

  bool _rememberNotification(String key) {
    if (key.trim().isEmpty) return true;
    if (_recentNotificationKeys.contains(key)) return false;
    _recentNotificationKeys.add(key);
    _recentNotificationOrder.add(key);
    if (_recentNotificationOrder.length > 80) {
      final oldKey = _recentNotificationOrder.removeAt(0);
      _recentNotificationKeys.remove(oldKey);
    }
    return true;
  }

  Future<void> _registerNotificationDevice() async {
    try {
      await api.registerNotificationDevice();
    } catch (error) {
      debugPrint('Notification device registration skipped: $error');
    }
  }

  String _message(Object error) {
    if (error is ApiException) return error.message;
    return 'Bir sorun oluştu. Lütfen tekrar dene.';
  }

  void _notifySafely() {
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
