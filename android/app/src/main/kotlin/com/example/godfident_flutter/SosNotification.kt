package com.example.godfident_flutter

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat

/**
 * Notifications of the floating Godfident Focus button. There is NO permanent SOS notification any more
 * (the old "Godfident — Your focus companion" notification with an SOS / Get Help action was removed).
 * What remains is the minimum Android requires:
 *
 *  - [build]: the silent, lowest-priority notification Android REQUIRES while the overlay service runs as a
 *    foreground service. It exists only while the floating button is switched on; it cannot be removed while
 *    the button is on (Android does not allow a foreground service without it), and it goes away when the
 *    button is switched off. Its own channel never shares a sound or id with reminders, alarms, the session
 *    timer or the focus-protection notification.
 *  - [postOpenPrompt]: a short-lived "tap to continue" that is offered ONLY if Android did not bring Godfident
 *    forward after the person chose something on the overlay. It dismisses itself after two minutes.
 *  - [removeLegacy]: upgrade clean-up of the old permanent notification and its channel.
 */
object SosNotification {
    const val ID = 4500
    const val PROMPT_ID = 4502
    const val LEGACY_CHANNEL = "godfident_sos"            // the removed permanent SOS notification's channel
    const val CHANNEL_BUTTON = "godfident_sos_button"     // the overlay service's required silent notification
    const val CHANNEL_PROMPT = "godfident_sos_prompt"     // "tap to continue" after a choice on the overlay

    private fun ensureChannels(c: Context) {
        if (Build.VERSION.SDK_INT < 26) return
        val nm = c.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (nm.getNotificationChannel(CHANNEL_BUTTON) == null) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL_BUTTON, "Floating Godfident Focus button", NotificationManager.IMPORTANCE_MIN).apply {
                    description = "Required by Android while the floating Godfident Focus button is on"
                    setShowBadge(false)
                    setSound(null, null)
                    enableVibration(false)
                    lockscreenVisibility = Notification.VISIBILITY_SECRET
                }
            )
        }
        if (nm.getNotificationChannel(CHANNEL_PROMPT) == null) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL_PROMPT, "Tap to continue", NotificationManager.IMPORTANCE_HIGH).apply {
                    description = "Offers a tap to continue when Android did not open Godfident for you"
                    setShowBadge(false)
                    lockscreenVisibility = Notification.VISIBILITY_SECRET
                }
            )
        }
    }

    private fun flags() = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT

    /** The foreground notification of the overlay service (id [ID]): minimal, silent, nothing on the lock screen. */
    fun build(c: Context): Notification {
        ensureChannels(c)
        val open = PendingIntent.getActivity(
            c, 4505,
            Intent(c, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            flags()
        )
        return NotificationCompat.Builder(c, CHANNEL_BUTTON)
            .setSmallIcon(android.R.drawable.ic_menu_help)
            .setContentTitle("Godfident Focus")
            .setContentText("The floating button is on")
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setSilent(true)
            .setVisibility(NotificationCompat.VISIBILITY_SECRET)
            .setPriority(NotificationCompat.PRIORITY_MIN)
            .setContentIntent(open)
            .build()
    }

    /**
     * Upgrade clean-up: earlier versions could keep a permanent "SOS / Get Help" notification. Removes it, its
     * channel and its saved switch. Idempotent and cheap, so it is safe to call on every start. Never throws.
     */
    fun removeLegacy(c: Context) {
        try {
            SosPrefs.clearLegacyNotificationSetting(c)
            val nm = c.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (Build.VERSION.SDK_INT >= 26 && nm.getNotificationChannel(LEGACY_CHANNEL) != null) {
                nm.deleteNotificationChannel(LEGACY_CHANNEL)
            }
            // Only the running overlay service owns id ID now; with no service there is nothing to show.
            if (!SosService.isRunning) nm.cancel(ID)
        } catch (_: Throwable) {
        }
    }

    /**
     * "Tap to continue": offered only if Android did not bring Godfident forward after a choice on the overlay.
     * [route] is where Godfident opens ("/sos" for a confirmed SOS, "/focus-open" for Start Focus).
     */
    fun postOpenPrompt(
        c: Context,
        route: String = "/sos",
        title: String = "Your five-minute session is ready",
        text: String = "Tap to open Godfident and begin."
    ) {
        ensureChannels(c)
        val open = PendingIntent.getActivity(
            c, if (route == "/sos") 4506 else 4507,
            Intent(c, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                putExtra(MainActivity.EXTRA_REDIRECT_ROUTE, route)
            },
            flags()
        )
        val n = NotificationCompat.Builder(c, CHANNEL_PROMPT)
            .setSmallIcon(android.R.drawable.ic_menu_help)
            .setContentTitle(title)
            .setContentText(text)
            .setAutoCancel(true)
            .setTimeoutAfter(2L * 60L * 1000L)
            .setVisibility(NotificationCompat.VISIBILITY_SECRET)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setContentIntent(open)
            .build()
        (c.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).notify(PROMPT_ID, n)
    }

    fun cancelPrompt(c: Context) {
        try {
            (c.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).cancel(PROMPT_ID)
        } catch (_: Throwable) {
        }
    }
}
