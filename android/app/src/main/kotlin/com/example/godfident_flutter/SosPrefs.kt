package com.example.godfident_flutter

import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper

/**
 * SOS settings and the one-shot "the person confirmed SOS" flag, kept in a private SharedPreferences file.
 *
 * Privacy: this stores only switches, the button's screen position and a timestamp. It never stores what
 * the person was doing, which app was open, or anything about a temptation, and nothing here is sent anywhere.
 */
object SosPrefs {
    private const val PREFS = "godfident_sos"
    private const val K_BUTTON = "button_enabled"
    private const val K_NOTIF_LEGACY = "notification_enabled" // the removed permanent SOS notification's switch
    private const val K_SIDE = "side"                 // 0 = left edge, 1 = right edge
    private const val K_Y = "y_fraction"              // 0..1 of the free screen height
    private const val K_HIDDEN_UNTIL = "hidden_until_ms"
    private const val K_PENDING_AT = "pending_at_ms"
    private const val K_ERROR = "last_error"

    /** A confirmation older than this is ignored (the app never came forward, so do not start a stale session). */
    const val PENDING_MAX_AGE_MS = 2L * 60L * 1000L

    private fun p(c: Context) = c.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    // OFF until the person turns it on: nothing appears over other apps by surprise.
    fun buttonEnabled(c: Context) = p(c).getBoolean(K_BUTTON, false)
    fun setButtonEnabled(c: Context, on: Boolean) = p(c).edit().putBoolean(K_BUTTON, on).apply()

    /** Forgets the switch of the permanent SOS notification that earlier versions had (upgrade clean-up). */
    fun clearLegacyNotificationSetting(c: Context) {
        val sp = p(c)
        if (sp.contains(K_NOTIF_LEGACY)) sp.edit().remove(K_NOTIF_LEGACY).apply()
    }

    fun side(c: Context) = p(c).getInt(K_SIDE, 1)
    fun yFraction(c: Context) = p(c).getFloat(K_Y, 0.45f)
    fun savePosition(c: Context, side: Int, yFraction: Float) =
        p(c).edit().putInt(K_SIDE, side).putFloat(K_Y, yFraction).apply()
    fun resetPosition(c: Context) = p(c).edit().remove(K_SIDE).remove(K_Y).apply()

    fun hiddenUntil(c: Context) = p(c).getLong(K_HIDDEN_UNTIL, 0L)
    fun setHiddenUntil(c: Context, atMs: Long) = p(c).edit().putLong(K_HIDDEN_UNTIL, atMs).apply()

    fun lastError(c: Context) = p(c).getString(K_ERROR, "") ?: ""
    fun setError(c: Context, e: String) = p(c).edit().putString(K_ERROR, e).apply()
    fun clearError(c: Context) = p(c).edit().remove(K_ERROR).apply()

    // ── "SOS confirmed" hand-off to Dart ─────────────────────────────
    fun markPending(c: Context) {
        p(c).edit().putLong(K_PENDING_AT, System.currentTimeMillis()).commit()
    }

    /** True while a confirmation is waiting to be picked up by the app. */
    fun pendingWaiting(c: Context): Boolean {
        val at = p(c).getLong(K_PENDING_AT, 0L)
        return at > 0L && System.currentTimeMillis() - at in 0..PENDING_MAX_AGE_MS
    }

    /** Reads AND clears the confirmation, so one tap can start at most one session. */
    @Synchronized
    fun consumePending(c: Context): Boolean {
        val waiting = pendingWaiting(c)
        p(c).edit().remove(K_PENDING_AT).commit()
        return waiting
    }
}

/** Opens Godfident from the floating button. Always call with the application context. */
object SosLauncher {
    /** Delay before "tap to continue" is offered, if Godfident has not come forward by itself. */
    private const val PROMPT_AFTER_MS = 3_500L

    private fun appIntent(c: Context) = Intent(c, MainActivity::class.java).apply {
        // Same flags the existing blocking code uses to bring Godfident to the front.
        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        putExtra(MainActivity.EXTRA_REDIRECT_ROUTE, "/sos")
    }

    private fun focusIntent(c: Context) = Intent(c, MainActivity::class.java).apply {
        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        putExtra(MainActivity.EXTRA_REDIRECT_ROUTE, "/focus-open")
    }

    /**
     * "Start Focus" on the floating menu: opens Godfident's normal Focus screen, where the person chooses the
     * duration and purpose as always. It starts no timer and no protection by itself. If Android refuses to
     * open the screen, a "tap to continue" notification is offered instead.
     */
    fun openFocus(c: Context) {
        try {
            c.startActivity(focusIntent(c))
        } catch (_: Throwable) {
            try {
                SosNotification.postOpenPrompt(
                    c, route = "/focus-open",
                    title = "Start your focus session",
                    text = "Tap to open Godfident."
                )
            } catch (_: Throwable) {
            }
        }
    }

    /**
     * Opens the in-app SOS screen WITHOUT confirming anything: it shows its own "Ready to refocus?"
     * question. Used when the overlay cannot be shown (permission missing).
     */
    fun openInApp(c: Context) {
        c.startActivity(appIntent(c))
    }

    /**
     * The person pressed YES. Records the confirmation and brings Godfident forward; the app starts the
     * five-minute session when it picks the confirmation up (SosScreen -> SosPlugin.consumePending).
     * If Android does not let Godfident come forward, a notification offers a tap to continue.
     */
    fun startConfirmed(c: Context) {
        SosPrefs.markPending(c)
        try {
            c.startActivity(appIntent(c))
        } catch (_: Throwable) {
            // handled by the delayed check below
        }
        Handler(Looper.getMainLooper()).postDelayed({
            try {
                if (SosPrefs.pendingWaiting(c)) SosNotification.postOpenPrompt(c)
            } catch (_: Throwable) {
            }
        }, PROMPT_AFTER_MS)
    }
}
