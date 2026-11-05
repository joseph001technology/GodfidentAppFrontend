package com.example.godfident_flutter

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import androidx.core.content.ContextCompat

/** Fires at the alarm time and starts the ringing service (or posts the reminder). */
class AlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        // NOTE: reminders created while offline have NEGATIVE ids. The old
        // "id < 0 -> return" silently dropped every one of them.
        val id = intent?.getIntExtra(AlarmScheduler.EXTRA_ID, Int.MIN_VALUE) ?: Int.MIN_VALUE
        if (id == Int.MIN_VALUE) return
        val alarm = AlarmScheduler.find(context, id) ?: return
        val now = System.currentTimeMillis()
        android.util.Log.d(
            "GodfidentAlarm",
            "[AlarmReceiver] onReceive id=$id at now=$now (${java.util.Date(now)}), scheduledWas=${alarm.whenMs} (${java.util.Date(alarm.whenMs)}), diffMs=${now - alarm.whenMs}"
        )
        // Re-arm (repeating) or forget (one-time) BEFORE ringing, so a crash
        // while ringing can never lose tomorrow's alarm.
        AlarmScheduler.onFired(context, id)

        if (AlarmScheduler.skipToday(context, alarm)) return // already prayed / read today

        // A scheduled Focus session that comes due while another session is running or FROZEN
        // does not ring: it waits in the queue (max 3, oldest dropped) until that session ends.
        // With nothing running or frozen it rings; Start begins an active session, Snooze rings it again.
        if (alarm.route.startsWith("/focus?start=") && !FocusQueue.isReplayId(id) && SessionUi.isBusy(context)) {
            FocusQueue.add(context, alarm)
            return
        }

        // Android delivered it noticeably after its time (Doze, no exact-alarm permission, a maker's battery
        // saver): say when it was due, so a late ring is never mistaken for a wrong time.
        val shown = if (now - alarm.whenMs > AlarmScheduler.LATE_NOTE_AFTER_MS && !alarm.body.contains("(due at "))
            AlarmScheduler.withNote(alarm, AlarmScheduler.dueNote(alarm.whenMs)) else alarm

        if (!alarm.ring) {
            AlarmRingService.postReminder(context, shown.id, shown.title, shown.body, shown.route, shown.soundUri)
            return
        }
        val svc = Intent(context, AlarmRingService::class.java)
            .putExtra("id", alarm.id)
            .putExtra("title", alarm.title)
            .putExtra("body", shown.body)
            .putExtra("route", alarm.route)
            .putExtra("sound", alarm.soundUri)
            .putExtra("max", alarm.maxSeconds)
            .putExtra("start", alarm.startLabel)
        try {
            ContextCompat.startForegroundService(context, svc)
        } catch (_: Exception) {
            // Last resort: at least show something.
            // The sound service was refused (e.g. Android would not let it start): still make a
            // noise - a notification on a channel that has the alarm sound.
            AlarmRingService.postReminder(context, shown.id, shown.title, shown.body, shown.route, shown.soundUri)
        }
    }
}
