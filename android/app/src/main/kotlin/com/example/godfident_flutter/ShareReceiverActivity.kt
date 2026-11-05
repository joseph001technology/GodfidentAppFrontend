package com.example.godfident_flutter

import android.app.Activity
import android.content.ComponentName
import android.content.Intent
import android.os.Bundle

/**
 * The target of Android's "Share > Godfident" (plain text: a video link).
 *
 * It has no screen. It immediately hands the same share to [MainActivity] in Godfident's own task and
 * closes, where OnlineVideoPlugin reads it. This keeps MainActivity's launch mode and its LAUNCHER filter
 * exactly as they were (so alarms, Focus sessions and normal launches behave as before) while making sure a
 * share opens Godfident itself rather than a copy inside the sharing app's task.
 */
class ShareReceiverActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        try {
            val act = intent?.action
            if (act == Intent.ACTION_SEND || act == Intent.ACTION_SEND_MULTIPLE) {
                val fwd = Intent(intent)
                fwd.component = ComponentName(this, MainActivity::class.java)
                fwd.flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
                intent.clipData?.let { fwd.clipData = it }
                fwd.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                startActivity(fwd)
            }
        } catch (_: Exception) {
            // Nothing sensible to show from here; the person simply stays in the sharing app.
        }
        finish()
    }
}
