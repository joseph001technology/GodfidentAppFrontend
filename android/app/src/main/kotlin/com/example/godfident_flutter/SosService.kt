package com.example.godfident_flutter

import android.animation.ValueAnimator
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.Shader
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.content.ContextCompat
import kotlin.math.hypot
import kotlin.math.max

/**
 * THE one floating "Godfident Focus" button and its menu / confirmation panel: real Android system-overlay
 * windows (TYPE_APPLICATION_OVERLAY), not Flutter widgets. (The class keeps its old name, SosService, so the
 * saved settings, the manifest entry and the restart logic keep working; it is now the single overlay for
 * BOTH "Start Focus" and "I Need God (SOS)".)
 *
 * What a tap does:
 *  1. Tapping the button only opens a compact menu with two choices. Nothing starts, nothing is restricted,
 *     the app below is not interrupted. Dragging the button is detected by a touch-slop check and NEVER
 *     opens the menu.
 *  2. "Start Focus" opens Godfident's normal Focus screen ([SosLauncher.openFocus]) where the person picks
 *     the duration and purpose exactly as before. It does not start a timer by itself and it is never turned
 *     into an SOS session.
 *  3. "I Need God (SOS)" shows "Ready to refocus?". Only "YES, START SOS" continues
 *     (see [SosLauncher.startConfirmed]). "Cancel", tapping outside the panel, or doing nothing for ~7 seconds
 *     just closes it. Time-out never activates SOS.
 *  4. Duplicate taps are ignored while a choice is being handled.
 *
 * One service hosts the button, so there is never more than one overlay. It runs as a foreground service
 * (specialUse, like the other Godfident services); Android requires that service to show one minimal,
 * silent notification while it runs, and that is the ONLY notification this feature keeps (there is no
 * permanent SOS notification any more). If the overlay permission is missing or revoked the service stops
 * itself and records why ([SosPrefs.lastError]) instead of crashing or leaving a stale window.
 */
class SosService : Service() {

    companion object {
        const val ACTION_START = "com.example.godfident_flutter.SOS_SERVICE_START"

        const val ERR_PERMISSION = "overlay_permission"
        const val ERR_OVERLAY = "overlay_failed"
        const val ERR_FOREGROUND = "foreground_start_failed"

        private const val CONFIRM_TIMEOUT_MS = 7_000L // brief: dismiss after roughly 5-8 seconds
        private const val MENU_TIMEOUT_MS = 8_000L    // the two-choice menu closes by itself too
        private const val BUTTON_DP = 44

        @Volatile var isRunning = false
        @Volatile var buttonShowing = false

        fun canDraw(c: Context): Boolean = Build.VERSION.SDK_INT < 23 || Settings.canDrawOverlays(c)

        /**
         * Starts the button if the person wants it and Android allows it; stops it otherwise. Called after any
         * setting changes. Never throws.
         */
        fun applyPrefs(c: Context) {
            try {
                if (SosPrefs.buttonEnabled(c)) {
                    if (!canDraw(c)) {
                        SosPrefs.setError(c, ERR_PERMISSION)
                        stopIfRunning(c)
                    } else {
                        ContextCompat.startForegroundService(c, Intent(c, SosService::class.java).setAction(ACTION_START))
                    }
                } else {
                    SosPrefs.clearError(c)
                    stopIfRunning(c)
                }
            } catch (_: Throwable) {
                SosPrefs.setError(c, ERR_FOREGROUND)
            }
        }

        /**
         * Brings the button back when it should be there: after a restart, when the app opens, after the person
         * grants the overlay permission. Also notices a revoked permission, and clears the old permanent SOS
         * notification left by earlier versions. Never throws.
         */
        fun restoreIfWanted(c: Context) {
            SosNotification.removeLegacy(c) // upgrade path: no permanent SOS notification survives
            try {
                if (SosPrefs.buttonEnabled(c)) {
                    if (!canDraw(c)) {
                        SosPrefs.setError(c, ERR_PERMISSION) // revoked (or never granted): say so, do not pretend
                        stopIfRunning(c)
                    } else if (!isRunning) {
                        ContextCompat.startForegroundService(c, Intent(c, SosService::class.java).setAction(ACTION_START))
                    }
                }
            } catch (_: Throwable) {
                // Android refused a background start; the next app open or heartbeat tries again.
            }
        }

        private fun stopIfRunning(c: Context) {
            try { c.stopService(Intent(c, SosService::class.java)) } catch (_: Throwable) {}
        }
    }

    private val handler = Handler(Looper.getMainLooper())
    private lateinit var wm: WindowManager
    private var button: View? = null
    private var buttonLp: WindowManager.LayoutParams? = null
    private var panel: LinearLayout? = null
    private var panelLp: WindowManager.LayoutParams? = null
    private var snapAnim: ValueAnimator? = null

    /** YES was pressed and is being handled: further taps are ignored. */
    private var confirming = false

    /** "Start Focus" was pressed and is being handled: further taps are ignored. */
    private var openingFocus = false
    private var lastTapAt = 0L

    private val autoDismiss = Runnable { dismissPanel() }
    private val unhide = Runnable {
        try { ensureButton() } catch (_: Throwable) {}
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        try { ServiceHealth.install(this) } catch (_: Throwable) {}
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // startForeground first, always (Android crashes the app if it is skipped after startForegroundService).
        try {
            startForeground(SosNotification.ID, SosNotification.build(this))
            isRunning = true
        } catch (_: Throwable) {
            SosPrefs.setError(this, ERR_FOREGROUND)
            stopSelf()
            return START_NOT_STICKY
        }
        if (!canDraw(this)) {
            SosPrefs.setError(this, ERR_PERMISSION)
            stopSelf()
            return START_NOT_STICKY
        }
        try {
            ensureButton()
        } catch (_: Throwable) {
            // Typically BadTokenException: the overlay permission was taken away in the meantime.
            SosPrefs.setError(this, if (canDraw(this)) ERR_OVERLAY else ERR_PERMISSION)
            stopSelf()
            return START_NOT_STICKY
        }
        // Nothing to show (button turned off): do not linger.
        if (!SosPrefs.buttonEnabled(this)) stopSelf()
        return START_STICKY
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        // Rotation / fold: re-place the button inside the new screen and close any open panel.
        try {
            dismissPanel()
            if (button != null) placeButton()
        } catch (_: Throwable) {
        }
    }

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        snapAnim?.cancel()
        removeButton()
        panel?.let { try { wm.removeView(it) } catch (_: Throwable) {} }
        panel = null
        panelLp = null
        isRunning = false
        buttonShowing = false
        if (Build.VERSION.SDK_INT >= 24) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
        super.onDestroy()
    }

    // ───────────── the button ─────────────

    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()
    private fun screenW() = resources.displayMetrics.widthPixels
    private fun screenH() = resources.displayMetrics.heightPixels

    @Suppress("DEPRECATION")
    private fun overlayType(): Int =
        if (Build.VERSION.SDK_INT >= 26) WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        else WindowManager.LayoutParams.TYPE_PHONE

    /** Adds the button, removes it, or schedules its return, according to the settings. */
    private fun ensureButton() {
        handler.removeCallbacks(unhide)
        if (!SosPrefs.buttonEnabled(this)) {
            removeButton()
            return
        }
        val now = System.currentTimeMillis()
        val hiddenUntil = SosPrefs.hiddenUntil(this)
        if (hiddenUntil > now) {
            // "Hide for a while": gone now, back by itself.
            removeButton()
            handler.postDelayed(unhide, hiddenUntil - now + 200L)
            return
        }
        if (button != null) placeButton() else addButton()
    }

    private fun addButton() {
        val size = dp(BUTTON_DP)
        val v = SosButtonView(this)
        val lp = WindowManager.LayoutParams(
            size, size, overlayType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT
        )
        lp.gravity = Gravity.TOP or Gravity.START
        positionFromPrefs(lp, size)
        v.setOnTouchListener(DragOrTap())
        wm.addView(v, lp) // may throw if the permission vanished: handled by the caller
        button = v
        buttonLp = lp
        buttonShowing = true
        SosPrefs.clearError(this)
    }

    private fun removeButton() {
        snapAnim?.cancel()
        button?.let { try { wm.removeView(it) } catch (_: Throwable) {} }
        button = null
        buttonLp = null
        buttonShowing = false
    }

    private fun positionFromPrefs(lp: WindowManager.LayoutParams, size: Int) {
        val maxX = (screenW() - size).coerceAtLeast(0)
        val maxY = (screenH() - size).coerceAtLeast(0)
        lp.x = if (SosPrefs.side(this) == 0) 0 else maxX
        lp.y = (SosPrefs.yFraction(this) * maxY).toInt().coerceIn(0, maxY)
    }

    private fun placeButton() {
        val v = button ?: return
        val lp = buttonLp ?: return
        positionFromPrefs(lp, lp.width)
        try { wm.updateViewLayout(v, lp) } catch (_: Throwable) {}
    }

    /** After a drag: glide to the nearest side edge and remember the place. */
    private fun snapToEdge() {
        val v = button ?: return
        val lp = buttonLp ?: return
        val size = lp.width
        val maxY = (screenH() - size).coerceAtLeast(1)
        val toRight = lp.x + size / 2 > screenW() / 2
        val targetX = if (toRight) (screenW() - size).coerceAtLeast(0) else 0
        SosPrefs.savePosition(this, if (toRight) 1 else 0, (lp.y.toFloat() / maxY).coerceIn(0f, 1f))
        snapAnim?.cancel()
        snapAnim = ValueAnimator.ofInt(lp.x, targetX).apply {
            duration = 160
            addUpdateListener { a ->
                lp.x = a.animatedValue as Int
                try { wm.updateViewLayout(v, lp) } catch (_: Throwable) { cancel() }
            }
            start()
        }
    }

    /**
     * Separates a drag from a tap. Once the finger has moved further than the touch slop the gesture is a drag
     * for good: it moves the button and, on release, can never count as a tap.
     */
    private inner class DragOrTap : View.OnTouchListener {
        private val slop = max(ViewConfiguration.get(this@SosService).scaledTouchSlop, dp(8))
        private var downX = 0f
        private var downY = 0f
        private var startX = 0
        private var startY = 0
        private var downAt = 0L
        private var dragging = false

        override fun onTouch(v: View, e: MotionEvent): Boolean {
            val lp = buttonLp ?: return false
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    snapAnim?.cancel()
                    downX = e.rawX; downY = e.rawY
                    startX = lp.x; startY = lp.y
                    downAt = e.eventTime
                    dragging = false
                    v.alpha = 1f
                    return true
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = e.rawX - downX
                    val dy = e.rawY - downY
                    if (!dragging && hypot(dx, dy) > slop) dragging = true
                    if (dragging) {
                        val maxX = (screenW() - lp.width).coerceAtLeast(0)
                        val maxY = (screenH() - lp.height).coerceAtLeast(0)
                        lp.x = (startX + dx).toInt().coerceIn(0, maxX)
                        lp.y = (startY + dy).toInt().coerceIn(0, maxY)
                        try { wm.updateViewLayout(v, lp) } catch (_: Throwable) {}
                    }
                    return true
                }
                MotionEvent.ACTION_UP -> {
                    v.alpha = 0.9f
                    if (dragging) {
                        snapToEdge() // a drag NEVER opens the confirmation
                    } else if (e.eventTime - downAt < 700L) {
                        v.performClick()
                        onButtonTapped()
                    }
                    dragging = false
                    return true
                }
                MotionEvent.ACTION_CANCEL -> {
                    v.alpha = 0.9f
                    if (dragging) snapToEdge()
                    dragging = false
                    return true
                }
            }
            return false
        }
    }

    private fun onButtonTapped() {
        val now = SystemClock.elapsedRealtime()
        // Duplicate taps: ignored while a panel is open, a choice is being handled, or right after the last tap.
        if (panel != null || confirming || openingFocus || now - lastTapAt < 600L) return
        lastTapAt = now
        try { showMenu() } catch (_: Throwable) {}
    }

    // ───────────── the menu and the confirmation (one panel window, two contents) ─────────────

    private fun lpTop(top: Int) = LinearLayout.LayoutParams(
        LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
    ).apply { topMargin = dp(top) }

    /** Opens the compact two-choice menu. Nothing starts here. */
    private fun showMenu() {
        if (panel != null) return
        val card = buildCard()
        fillMenu(card)
        val lp = WindowManager.LayoutParams(
            minOf(screenW() - dp(32), dp(360)), WindowManager.LayoutParams.WRAP_CONTENT, overlayType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT
        )
        lp.gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
        lp.y = dp(96)
        wm.addView(card, lp)
        panel = card
        panelLp = lp
        // No choice: close by itself. This NEVER starts anything.
        armAutoDismiss(MENU_TIMEOUT_MS)
    }

    /** Swaps the menu for "Ready to refocus?" inside the same window. Still nothing has started. */
    private fun showConfirmStep() {
        val card = panel ?: return
        if (confirming || openingFocus) return
        card.removeAllViews()
        fillConfirm(card)
        try { panelLp?.let { wm.updateViewLayout(card, it) } } catch (_: Throwable) {}
        armAutoDismiss(CONFIRM_TIMEOUT_MS) // ignored question: close it, never start SOS
    }

    private fun armAutoDismiss(ms: Long) {
        handler.removeCallbacks(autoDismiss)
        handler.postDelayed(autoDismiss, ms)
    }

    private fun buildCard(): LinearLayout = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(20), dp(18), dp(20), dp(10))
        background = GradientDrawable().apply {
            setColor(0xFFFAF6EC.toInt())                 // Godfident ivory
            cornerRadius = dp(20).toFloat()
            setStroke(dp(1), 0xFFC79A45.toInt())         // Godfident gold
        }
        elevation = dp(10).toFloat()
        isClickable = true
        // A touch outside the panel closes it (nothing starts).
        setOnTouchListener { _, e ->
            if (e.actionMasked == MotionEvent.ACTION_OUTSIDE) { dismissPanel(); true } else false
        }
    }

    private fun goldButton(label: String, onClick: () -> Unit) = TextView(this).apply {
        text = label
        textSize = 15f
        typeface = Typeface.DEFAULT_BOLD
        gravity = Gravity.CENTER
        minHeight = dp(52)
        setTextColor(0xFF1B2A4C.toInt())
        background = GradientDrawable(
            GradientDrawable.Orientation.TOP_BOTTOM, intArrayOf(0xFFD9B36C.toInt(), 0xFFC79A45.toInt())
        ).apply { cornerRadius = dp(14).toFloat() }
        isClickable = true
        setOnClickListener { onClick() }
    }

    private fun outlineButton(label: String, onClick: () -> Unit) = TextView(this).apply {
        text = label
        textSize = 15f
        typeface = Typeface.DEFAULT_BOLD
        gravity = Gravity.CENTER
        minHeight = dp(52)
        setTextColor(0xFF1B2A4C.toInt())
        background = GradientDrawable().apply {
            setColor(0xFFFFFFFF.toInt())
            cornerRadius = dp(14).toFloat()
            setStroke(dp(2), 0xFFC79A45.toInt())
        }
        isClickable = true
        setOnClickListener { onClick() }
    }

    /** Menu content: the two choices, nothing else. */
    private fun fillMenu(card: LinearLayout) {
        card.addView(TextView(this).apply {
            text = "Godfident Focus"
            textSize = 19f
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(0xFF1B2A4C.toInt())
        }, lpTop(0))
        card.addView(goldButton("Start Focus") { onStartFocus() }, lpTop(14))
        card.addView(outlineButton("I Need God (SOS)") { showConfirmStep() }, lpTop(8))
        card.addView(TextView(this).apply {
            text = "This closes by itself. Nothing starts until you choose."
            textSize = 11f
            gravity = Gravity.CENTER
            setTextColor(0xFF8A8D9C.toInt())
            setPadding(0, dp(8), 0, 0)
        }, lpTop(0))
    }

    /** The SOS confirmation content (same wording as before). */
    private fun fillConfirm(card: LinearLayout) {
        card.addView(TextView(this).apply {
            text = "Ready to refocus?"
            textSize = 19f
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(0xFF1B2A4C.toInt())
        }, lpTop(0))
        card.addView(TextView(this).apply {
            text = "Start your five-minute session and reconnect with God."
            textSize = 15f
            setTextColor(0xFF666B7C.toInt())
        }, lpTop(6))
        card.addView(goldButton("YES, START SOS") { onYes() }, lpTop(16))
        card.addView(TextView(this).apply {
            text = "Cancel — keep doing what I’m doing"
            textSize = 14f
            typeface = Typeface.DEFAULT_BOLD
            gravity = Gravity.CENTER
            minHeight = dp(48)
            setTextColor(0xFFA9803B.toInt())
            isClickable = true
            setOnClickListener { dismissPanel() }
        }, lpTop(4))
        card.addView(TextView(this).apply {
            text = "This closes by itself. Nothing starts unless you tap YES."
            textSize = 11f
            gravity = Gravity.CENTER
            setTextColor(0xFF8A8D9C.toInt())
        }, lpTop(0))
    }

    /** "Start Focus": open Godfident's normal Focus screen. It does not start a timer or SOS by itself. */
    private fun onStartFocus() {
        if (openingFocus || confirming) return // a second tap is ignored
        openingFocus = true
        handler.removeCallbacks(autoDismiss)
        SosLauncher.openFocus(applicationContext)
        handler.postDelayed({
            openingFocus = false
            dismissPanel()
        }, 700L)
    }

    private fun onYes() {
        if (confirming || openingFocus) return // a second tap on YES is ignored
        confirming = true
        handler.removeCallbacks(autoDismiss)
        // Launch while the panel is still on screen: an app with a visible window may bring its screen forward.
        SosLauncher.startConfirmed(applicationContext)
        handler.postDelayed({
            confirming = false
            dismissPanel()
        }, 700L)
    }

    private fun dismissPanel() {
        handler.removeCallbacks(autoDismiss)
        panel?.let { try { wm.removeView(it) } catch (_: Throwable) {} }
        panel = null
        panelLp = null
        // The button is switched off: nothing left to host.
        if (!confirming && !openingFocus && !SosPrefs.buttonEnabled(this)) stopSelf()
    }
}

/** The small gold Godfident Focus button: a gold disc with an ivory cross. Drawn here so no image asset is needed. */
private class SosButtonView(context: Context) : View(context) {
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
    private val rim = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; color = 0xFFFAF6EC.toInt() }
    private val glyph = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        color = 0xFFFAF6EC.toInt()
    }

    init {
        contentDescription = "Godfident Focus. Tap to start a focus session or ask for a five-minute SOS refocus."
        alpha = 0.9f
        isClickable = true
    }

    override fun performClick(): Boolean = super.performClick()

    override fun onDraw(canvas: Canvas) {
        val w = width.toFloat()
        val r = w / 2f
        fill.shader = LinearGradient(0f, 0f, 0f, w, 0xFFD9B36C.toInt(), 0xFFA9803B.toInt(), Shader.TileMode.CLAMP)
        canvas.drawCircle(r, r, r - 1f, fill)
        rim.strokeWidth = w * 0.04f
        canvas.drawCircle(r, r, r - w * 0.07f, rim)
        glyph.strokeWidth = w * 0.09f
        val a = w * 0.22f
        canvas.drawLine(r, r - a, r, r + a * 1.15f, glyph)
        canvas.drawLine(r - a * 0.72f, r - a * 0.2f, r + a * 0.72f, r - a * 0.2f, glyph)
    }
}
