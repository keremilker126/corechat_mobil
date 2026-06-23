import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class VoiceBackgroundService {
  static const MethodChannel _channel = MethodChannel(
    'corechat/voice_background',
  );

  static Future<void> start() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('start');
    } catch (error) {
      debugPrint('Voice foreground service start skipped: $error');
    }
  }

  static Future<void> stop() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('stop');
    } catch (error) {
      debugPrint('Voice foreground service stop skipped: $error');
    }
  }
}
