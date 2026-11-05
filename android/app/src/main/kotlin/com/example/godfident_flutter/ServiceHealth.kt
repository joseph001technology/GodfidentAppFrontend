package com.example.godfident_flutter

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.Context
import android.os.Build

/**
 * Evidence about WHY Godfident's protection stopped, so "Godfident Focus keeps turning off" can be
 * diagnosed instead of guessed.
 *
 * Android switches an accessibility service OFF when the app's process is force-stopped (by the user,
 * or by a phone cleaner / battery manager such as Phone Master, Optimizer, Security) or when the process
 * crashes. This file records, on the phone only and with no personal data:
 *  - the last crash of the app (exception class and the Godfident method it happened in, never its message);
 *  - when the accessibility service last connected / was unbound by the system;
 *  - on Android 11+, the reasons Android itself recorded for the last process exits.
 * Nothing here is sent anywhere. The Permissions screen reads it through the `serviceHealth` channel call.
 */
object ServiceHealth {
    private const val PREFS = "godfident_health"
    private const val K_CRASH_AT = "crash_at"
    private const val K_CRASH = "crash"
    private const val K_CONNECTED_AT = "a11y_connected_at"
    private const val K_UNBIND_AT = "a11y_unbind_at"
    private const val K_UNBIND_COUNT = "a11y_unbind_count"

    @Volatile private var installed = false

    private fun p(c: Context) = c.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /**
     * Remembers the last crash, then lets Android's normal crash handling continue unchanged.
     * Safe to call from every entry point: it installs itself once per process.
     */
    @Synchronized
    fun install(c: Context) {
        if (installed) return
        installed = true
        val app = c.applicationContext
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, error ->
            try {
                val top = error.stackTrace.firstOrNull { it.className.startsWith("com.example.godfident_flutter") }
                    ?: error.stackTrace.firstOrNull()
                val where = if (top == null) "unknown" else "${top.className.substringAfterLast('.')}.${top.methodName}:${top.lineNumber}"
                // The exception MESSAGE is deliberately not stored: it could contain user text.
                app.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
                    .putLong(K_CRASH_AT, System.currentTimeMillis())
                    .putString(K_CRASH, "${error.javaClass.simpleName} in $where (thread ${thread.name})")
                    .commit() // synchronous: the process is about to die
            } catch (_: Throwable) {
            }
            previous?.uncaughtException(thread, error)
        }
    }

    fun noteConnected(c: Context) {
        try { p(c).edit().putLong(K_CONNECTED_AT, System.currentTimeMillis()).apply() } catch (_: Throwable) {}
    }

    fun noteUnbind(c: Context) {
        try {
            val sp = p(c)
            sp.edit()
                .putLong(K_UNBIND_AT, System.currentTimeMillis())
                .putInt(K_UNBIND_COUNT, sp.getInt(K_UNBIND_COUNT, 0) + 1)
                .apply()
        } catch (_: Throwable) {}
    }

    private fun reasonName(r: Int): String = when (r) {
        ApplicationExitInfo.REASON_ANR -> "anr"
        ApplicationExitInfo.REASON_CRASH -> "crash"
        ApplicationExitInfo.REASON_CRASH_NATIVE -> "crash_native"
        ApplicationExitInfo.REASON_DEPENDENCY_DIED -> "dependency_died"
        ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE -> "excessive_resource_usage"
        ApplicationExitInfo.REASON_EXIT_SELF -> "exit_self"
        ApplicationExitInfo.REASON_INITIALIZATION_FAILURE -> "initialization_failure"
        ApplicationExitInfo.REASON_LOW_MEMORY -> "low_memory"
        ApplicationExitInfo.REASON_PERMISSION_CHANGE -> "permission_change"
        ApplicationExitInfo.REASON_SIGNALED -> "signaled"
        ApplicationExitInfo.REASON_USER_REQUESTED -> "user_requested"
        ApplicationExitInfo.REASON_USER_STOPPED -> "user_stopped"
        ApplicationExitInfo.REASON_OTHER -> "other"
        ApplicationExitInfo.REASON_UNKNOWN -> "unknown"
        else -> "code_$r"
    }

    /** Map for Dart: {a11yConnected, crash, crashAtMs, connectedAtMs, unbindAtMs, unbindCount, exits[], likely}. */
    fun report(c: Context): Map<String, Any?> {
        val sp = p(c)
        val exits = mutableListOf<Map<String, Any?>>()
        if (Build.VERSION.SDK_INT >= 30) {
            try {
                val am = c.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                for (e in am.getHistoricalProcessExitReasons(c.packageName, 0, 6)) {
                    exits.add(
                        mapOf(
                            "reason" to reasonName(e.reason),
                            "atMs" to e.timestamp,
                            "note" to (e.description ?: "")
                        )
                    )
                }
            } catch (_: Throwable) {
            }
        }
        // The most recent exit that was not the app closing itself tells what most likely happened.
        val last = exits.firstOrNull { it["reason"] != "exit_self" }?.get("reason") as String?
        val likely = when (last) {
            "user_requested", "user_stopped" -> "force_stop"
            "crash", "crash_native" -> "crash"
            "anr" -> "anr"
            "low_memory" -> "memory"
            "excessive_resource_usage" -> "resources"
            null -> if (sp.getLong(K_CRASH_AT, 0L) > 0L) "crash" else "unknown"
            else -> "other"
        }
        return mapOf(
            "a11yConnected" to FocusAccessibilityService.isConnected,
            "crash" to (sp.getString(K_CRASH, "") ?: ""),
            "crashAtMs" to sp.getLong(K_CRASH_AT, 0L),
            "connectedAtMs" to sp.getLong(K_CONNECTED_AT, 0L),
            "unbindAtMs" to sp.getLong(K_UNBIND_AT, 0L),
            "unbindCount" to sp.getInt(K_UNBIND_COUNT, 0),
            "exits" to exits,
            "likely" to likely
        )
    }
}
