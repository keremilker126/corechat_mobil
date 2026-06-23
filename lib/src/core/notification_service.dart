import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class NotificationService {
  static const MethodChannel _channel = MethodChannel(
    'corechat/notifications',
  );

  bool _ready = false;
  int _nextId = 1000;

  Future<void> init() async {
    if (_ready) return;
    if (!_notificationsSupported) return;
    try {
      if (Platform.isAndroid) {
        await _channel.invokeMethod<void>('init');
      }
      _ready = true;
    } catch (error) {
      debugPrint('Notification init skipped: $error');
      _ready = false;
    }
  }

  Future<void> showMessage({
    required String title,
    required String body,
    String? payload,
  }) async {
    if (!_ready) await init();
    if (!_ready) return;
    try {
      if (Platform.isAndroid) {
        await _channel.invokeMethod<void>('show', {
          'id': _nextId++,
          'title': title,
          'body': body,
          'payload': payload,
        });
      } else {
        debugPrint('Notification skipped on this desktop platform: $title');
      }
    } catch (error) {
      debugPrint('Notification skipped: $error');
    }
  }
}

bool get _notificationsSupported =>
    !kIsWeb &&
    (Platform.isAndroid || Platform.isLinux || Platform.isWindows);
