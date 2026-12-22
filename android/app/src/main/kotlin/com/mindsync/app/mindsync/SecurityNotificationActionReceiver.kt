package com.mindsync.app.mindsync

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Handles the "That Was Me" notification button in the background. It dispatches to the running
 * Flutter app, or queues the acknowledgement for the next sync when the app is not running.
 */
class SecurityNotificationActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action != SecurityNotifier.ACTION_ACK_LOGIN) return
        val notifId = intent.getStringExtra(SecurityNotifier.EXTRA_NOTIF_ID) ?: return
        SecurityNotifier.cancel(context, notifId)

        if (!MainActivity.dispatchNotificationAction(notifId, "ack")) {
            SecurityNotifier.enqueuePendingAck(context, notifId)
        }
    }
}
