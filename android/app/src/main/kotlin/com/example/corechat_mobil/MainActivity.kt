package com.example.corechat_mobil

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "corechat/voice_background"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    try {
                        VoiceForegroundService.start(this)
                        result.success(null)
                    } catch (error: Exception) {
                        result.error(
                            "VOICE_FOREGROUND_START",
                            error.localizedMessage,
                            null
                        )
                    }
                }
                "stop" -> {
                    try {
                        VoiceForegroundService.stop(this)
                        result.success(null)
                    } catch (error: Exception) {
                        result.error(
                            "VOICE_FOREGROUND_STOP",
                            error.localizedMessage,
                            null
                        )
                    }
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "corechat/notifications"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "init" -> {
                    try {
                        ensureMessageNotificationChannel()
                        requestNotificationPermissionIfNeeded()
                        result.success(null)
                    } catch (error: Exception) {
                        result.error(
                            "NOTIFICATION_INIT",
                            error.localizedMessage,
                            null
                        )
                    }
                }
                "show" -> {
                    try {
                        ensureMessageNotificationChannel()
                        showMessageNotification(
                            call.argument<Int>("id") ?: 1000,
                            call.argument<String>("title") ?: "CoreChat",
                            call.argument<String>("body") ?: ""
                        )
                        result.success(null)
                    } catch (error: Exception) {
                        result.error(
                            "NOTIFICATION_SHOW",
                            error.localizedMessage,
                            null
                        )
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun requestNotificationPermissionIfNeeded() {
        if (Build.VERSION.SDK_INT < 33) return
        if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 4100)
    }

    private fun ensureMessageNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val channel = NotificationChannel(
            MESSAGE_CHANNEL_ID,
            "CoreChat mesajları",
            NotificationManager.IMPORTANCE_HIGH
        )
        channel.description = "Yeni mesaj ve sohbet bildirimleri"
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(channel)
    }

    @Suppress("DEPRECATION")
    private fun showMessageNotification(id: Int, title: String, body: String) {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, MESSAGE_CHANNEL_ID)
        } else {
            Notification.Builder(this)
        }
        val notification = builder
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(title)
            .setContentText(body)
            .setAutoCancel(true)
            .build()
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.notify(id, notification)
    }

    companion object {
        private const val MESSAGE_CHANNEL_ID = "corechat_messages"
    }
}
