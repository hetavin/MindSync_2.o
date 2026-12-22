package com.mindsync.app.mindsync

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build

/**
 * Renders native Android system notifications for MindSync account security alerts, with
 * "That Was Me" and "Secure Account" action buttons and direct links into the app.
 */
object SecurityNotifier {
    const val CHANNEL_ID = "mindsync_security_alerts"
    const val CHANNEL_NAME = "Security Alerts"
    const val EXTRA_NOTIF_ID = "mindsync_sec_notif_id"
    const val EXTRA_ACTION = "mindsync_sec_action"
    const val ACTION_ACK_LOGIN = "com.mindsync.app.mindsync.ACTION_ACK_LOGIN"

    private const val PREFS_NAME = "mindsync_security_prefs"
    private const val KEY_SHOWN_IDS = "shown_notif_ids"
    private const val KEY_PENDING_ACKS = "pending_ack_ids"

    fun hasPermission(context: Context): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            return context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            return nm?.areNotificationsEnabled() ?: true
        }
        return true
    }

    fun ensureChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        if (nm.getNotificationChannel(CHANNEL_ID) != null) return
        val ch = NotificationChannel(
            CHANNEL_ID,
            CHANNEL_NAME,
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = "Critical alerts for new logins, password changes, security settings, and device removals."
            enableVibration(true)
            enableLights(true)
        }
        nm.createNotificationChannel(ch)
    }

    /** True when this alert was already shown. Otherwise records it (the newest 200 are kept). */
    @Synchronized
    private fun markShownAndCheckDuplicate(context: Context, notifId: String): Boolean {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val existing = prefs.getStringSet(KEY_SHOWN_IDS, emptySet())?.toMutableSet() ?: mutableSetOf()
        if (existing.contains(notifId)) return true
        existing.add(notifId)
        val trimmed = if (existing.size > 200) existing.drop(existing.size - 200).toSet() else existing
        prefs.edit().putStringSet(KEY_SHOWN_IDS, trimmed).apply()
        return false
    }

    /** A "That was me" tap that happened while the app was not running; Dart sends it on the next sync. */
    @Synchronized
    fun enqueuePendingAck(context: Context, notifId: String) {
        if (notifId.isBlank()) return
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val list = prefs.getStringSet(KEY_PENDING_ACKS, emptySet())?.toMutableSet() ?: mutableSetOf()
        list.add(notifId)
        prefs.edit().putStringSet(KEY_PENDING_ACKS, list).apply()
    }

    @Synchronized
    fun drainPendingAcks(context: Context): List<String> {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val list = prefs.getStringSet(KEY_PENDING_ACKS, emptySet())?.toList() ?: emptyList()
        if (list.isNotEmpty()) {
            prefs.edit().remove(KEY_PENDING_ACKS).apply()
        }
        return list
    }

    fun showSecurityNotification(
        context: Context,
        id: String,
        eventType: String,
        severity: String,
        title: String,
        message: String,
        deviceName: String?,
        deviceType: String?,
        os: String?,
        location: String?,
        timeLabel: String?,
    ) {
        if (id.isBlank() || !hasPermission(context)) return
        if (markShownAndCheckDuplicate(context, id)) return
        ensureChannel(context)

        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        val codeBase = id.hashCode()
        val mutFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }

        // 1. Tapping the body opens the app on the alert.
        val openIntent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_NEW_TASK
            putExtra(EXTRA_NOTIF_ID, id)
            putExtra(EXTRA_ACTION, "open")
        }
        val openPi = PendingIntent.getActivity(context, codeBase, openIntent, mutFlags)

        // 2. "Secure Account" opens the app on the security settings.
        val secureIntent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_NEW_TASK
            putExtra(EXTRA_NOTIF_ID, id)
            putExtra(EXTRA_ACTION, "secure")
        }
        val securePi = PendingIntent.getActivity(context, codeBase xor 0x1111, secureIntent, mutFlags)

        // 3. "That Was Me" is handled by the receiver, without opening the app.
        val ackIntent = Intent(context, SecurityNotificationActionReceiver::class.java).apply {
            action = ACTION_ACK_LOGIN
            putExtra(EXTRA_NOTIF_ID, id)
        }
        val ackPi = PendingIntent.getBroadcast(context, codeBase xor 0x2222, ackIntent, mutFlags)

        val detailLines = buildList {
            if (message.isNotBlank()) add(message)
            val devLine = listOfNotNull(
                deviceName?.trim()?.takeIf { it.isNotEmpty() },
                listOfNotNull(
                    deviceType?.trim()?.takeIf { it.isNotEmpty() },
                    os?.trim()?.takeIf { it.isNotEmpty() },
                ).joinToString(" · ").takeIf { it.isNotEmpty() },
            ).joinToString(" — ")
            if (devLine.isNotEmpty()) add("Device: $devLine")
            val whenWhere = listOfNotNull(
                location?.trim()?.takeIf { it.isNotEmpty() },
                timeLabel?.trim()?.takeIf { it.isNotEmpty() },
            ).joinToString(" · ")
            if (whenWhere.isNotEmpty()) add(whenWhere)
        }.joinToString("\n")

        @Suppress("DEPRECATION")
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, CHANNEL_ID)
        } else {
            Notification.Builder(context).setPriority(Notification.PRIORITY_HIGH)
        }

        builder
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(title.ifBlank { "MindSync Security Alert" })
            .setContentText(message.ifBlank { "Security activity detected on your account." })
            .setStyle(Notification.BigTextStyle().bigText(detailLines))
            .setAutoCancel(true)
            .setContentIntent(openPi)
            .setCategory(Notification.CATEGORY_ALARM)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.KITKAT_WATCH) {
            val primaryLabel = if (eventType == "new_device_login") "That Was Me" else "Acknowledge"
            builder.addAction(Notification.Action.Builder(null, primaryLabel, ackPi).build())
            builder.addAction(Notification.Action.Builder(null, "Secure Account", securePi).build())
        }

        nm.notify(id, codeBase, builder.build())
    }

    fun cancel(context: Context, id: String) {
        if (id.isBlank()) return
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        nm.cancel(id, id.hashCode())
    }
}
