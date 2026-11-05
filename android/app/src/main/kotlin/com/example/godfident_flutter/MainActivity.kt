package com.example.godfident_flutter

import android.app.AppOpsManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.net.VpnService
import android.os.Build
import android.os.Bundle
import android.provider.MediaStore
import android.provider.Settings
import android.content.ContentUris
import android.util.Size
import androidx.core.content.ContextCompat
import androidx.core.graphics.drawable.toBitmap
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream

/**
 * Method channel `com.godfident/focus_blocking` — the bridge between the Dart
 * restriction screens and the real Android enforcement:
 *  - [FocusBlockingService]    blocks launching of chosen apps (UsageStats)
 *  - [WebsiteBlockVpnService]  blocks chosen domains system-wide (local VPN/DNS)
 */
class MainActivity : AudioServiceActivity() {

    companion object {
        const val CHANNEL = "com.godfident/focus_blocking"
        const val EXTRA_BLOCKED_APP_LABEL = "extra_blocked_app_label"
        const val EXTRA_ALARM_ROUTE = "extra_alarm_route"
        /** A blocked website was closed: open the page that points back to God (Universal Rules or Bible). */
        const val EXTRA_REDIRECT_ROUTE = "extra_redirect_route"
        private const val REQ_VPN = 7001
        private const val REQ_PICK_AUDIO = 7002
    }

    private var pendingBlockedAppLabel: String? = null
    private var pendingAlarmRoute: String? = null
    private var channel: MethodChannel? = null
    private var pendingVpnResult: MethodChannel.Result? = null
    private var pendingPickResult: MethodChannel.Result? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        try { ServiceHealth.install(this) } catch (_: Throwable) {} // remembers crashes (ServiceHealth.kt)
        consumeBlockedAppExtra(intent)
        consumeAlarmRoute(intent)
        consumeRedirect(intent)
        // Start (or re-arm) everything that keeps reminders and Focus sessions alive in the background.
        try { Guardian.ensure(this) } catch (_: Exception) {}
    }

    override fun onResume() {
        super.onResume()
        // Back from Android's overlay-permission screen (or any other): start / repair the floating Godfident
        // Focus button if the person has turned it on. Never throws.
        try { SosService.restoreIfWanted(this) } catch (_: Throwable) {}
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        consumeBlockedAppExtra(intent)
        consumeAlarmRoute(intent)
        consumeRedirect(intent)
    }

    private fun consumeRedirect(intent: Intent?) {
        val route = intent?.getStringExtra(EXTRA_REDIRECT_ROUTE) ?: return
        intent.removeExtra(EXTRA_REDIRECT_ROUTE)
        val ch = channel
        if (ch != null) ch.invokeMethod("onAlarmRoute", route) else pendingAlarmRoute = route
    }

    /** Opened from a ringing alarm: stop the sound and tell Dart where to go. */
    private fun consumeAlarmRoute(intent: Intent?) {
        val route = intent?.getStringExtra(EXTRA_ALARM_ROUTE) ?: return
        intent.removeExtra(EXTRA_ALARM_ROUTE)
        try { AlarmRingService.stop(this) } catch (_: Exception) {}
        val ch = channel
        if (ch != null) ch.invokeMethod("onAlarmRoute", route) else pendingAlarmRoute = route
    }

    private fun consumeBlockedAppExtra(intent: Intent?) {
        intent?.getStringExtra(EXTRA_BLOCKED_APP_LABEL)?.let { label ->
            pendingBlockedAppLabel = label
            focusPrefs().edit().putString(FocusBlockingService.KEY_LAST_BLOCKED_LABEL, label).apply()
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == REQ_VPN) {
            pendingVpnResult?.success(resultCode == RESULT_OK)
            pendingVpnResult = null
            return
        }
        if (requestCode == REQ_PICK_AUDIO) {
            val res = pendingPickResult
            pendingPickResult = null
            if (res == null) return
            if (resultCode != RESULT_OK || data == null) { res.success(emptyList<Map<String, Any?>>()); return }
            val uris = mutableListOf<Uri>()
            data.data?.let { uris.add(it) }
            data.clipData?.let { cd -> for (i in 0 until cd.itemCount) uris.add(cd.getItemAt(i).uri) }
            Thread {
                val out = uris.mapNotNull { describePickedAudio(it) }
                runOnUiThread { res.success(out) }
            }.start()
            return
        }
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
    }

    private fun focusPrefs() =
        getSharedPreferences(FocusBlockingService.PREFS_NAME, Context.MODE_PRIVATE)

    private fun webPrefs() =
        getSharedPreferences(WebsiteBlockVpnService.PREFS, Context.MODE_PRIVATE)

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // Permanent Movies/Godfident video folder (own channel; does not touch the blocking code).
        flutterEngine.plugins.add(VideoFolderPlugin())

        // Online videos: saved links (local database), Android share intake, in-app viewer launcher.
        flutterEngine.plugins.add(OnlineVideoPlugin())

        // Floating Godfident Focus button (Start Focus / SOS) and the confirmed-SOS hand-off (own channel `com.godfident/sos`).
        flutterEngine.plugins.add(SosPlugin())

        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        channel = ch
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                // ───── app restriction / focus session ─────
                "hasUsageAccess" -> result.success(hasUsageAccess())

                // ───── daily app time limits (see AppLimits.kt) ─────
                "limitsList" -> {
                    val out = AppLimits.all(this).values.map { l ->
                        val used = AppLimits.usedTodayMs(this, l.pkg)
                        mapOf(
                            "packageName" to l.pkg, "label" to l.label, "minutes" to l.minutes,
                            "setAt" to l.setAt, "lockedUntil" to l.lockedUntil,
                            "usedMs" to used
                        )
                    }
                    result.success(out)
                }
                "limitSet" -> result.success(
                    AppLimits.set(
                        this, call.argument<String>("packageName") ?: "",
                        call.argument<String>("label") ?: "", call.argument<Int>("minutes") ?: 0
                    )
                )
                "limitRemove" -> result.success(AppLimits.remove(this, call.argument<String>("packageName") ?: ""))

                "requestUsageAccess" -> {
                    startActivity(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    result.success(null)
                }

                "getInstalledApps" -> Thread {
                    val apps = try { getInstalledLaunchableApps() } catch (_: Exception) { emptyList() }
                    runOnUiThread { result.success(apps) }
                }.start()

                "startFocusSession" -> {
                    val packages = call.argument<List<String>>("blockedPackages") ?: emptyList()
                    val endAt = (call.argument<Number>("endAtMs"))?.toLong() ?: 0L
                    val allowOnly = call.argument<Boolean>("allowOnly") ?: false
                    val intent = Intent(this, FocusBlockingService::class.java).apply {
                        putStringArrayListExtra(FocusBlockingService.EXTRA_BLOCKED_PACKAGES, ArrayList(packages))
                        putExtra(FocusBlockingService.EXTRA_END_AT, endAt)
                        putExtra(FocusBlockingService.EXTRA_ALLOW_ONLY, allowOnly)
                    }
                    ContextCompat.startForegroundService(this, intent)
                    result.success(true)
                }

                "stopFocusSession" -> {
                    focusPrefs().edit().putBoolean(FocusBlockingService.KEY_SESSION_ACTIVE, false).apply()
                    stopService(Intent(this, FocusBlockingService::class.java))
                    result.success(true)
                }

                "isSessionActive" -> result.success(sessionInfo()["active"])

                "getSessionInfo" -> result.success(sessionInfo())

                "getBlockedAttemptCount" ->
                    result.success(focusPrefs().getInt(FocusBlockingService.KEY_BLOCKED_ATTEMPT_COUNT, 0))

                "getLastBlockedApp" -> {
                    val prefs = focusPrefs()
                    val label = pendingBlockedAppLabel
                        ?: prefs.getString(FocusBlockingService.KEY_LAST_BLOCKED_LABEL, null)
                    pendingBlockedAppLabel = null
                    prefs.edit().remove(FocusBlockingService.KEY_LAST_BLOCKED_LABEL).apply()
                    result.success(label)
                }

                // ───── Safe Browsing (VPN/DNS) ─────
                "websiteStatus" -> result.success(websiteStatus())

                // ───── accessibility (instant app blocking) ─────
                "isAccessibilityEnabled" -> result.success(FocusAccessibilityService.isEnabled(this))

                "openAccessibilitySettings" -> {
                    startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    result.success(null)
                }

                "getSdkInt" -> result.success(Build.VERSION.SDK_INT)

                // Why did protection stop? Crash / force-stop evidence kept on the phone (ServiceHealth.kt).
                "serviceHealth" -> result.success(ServiceHealth.report(this))

                // ───── ringing alarms (reminder alarms, pre-set Focus sessions) ─────
                "scheduleAlarm" -> {
                    try {
                        AlarmScheduler.schedule(
                            this,
                            AlarmScheduler.Alarm(
                                id = call.argument<Int>("id") ?: 0,
                                whenMs = (call.argument<Number>("whenMs") ?: 0).toLong(),
                                repeatMs = (call.argument<Number>("repeatMs") ?: 0).toLong(),
                                title = call.argument<String>("title") ?: "",
                                body = call.argument<String>("body") ?: "",
                                route = call.argument<String>("route") ?: "",
                                soundUri = resolveSound(call.argument<String>("sound") ?: ""),
                                maxSeconds = call.argument<Int>("maxSeconds") ?: 60,
                                startLabel = call.argument<String>("startLabel") ?: "",
                                ring = call.argument<Boolean>("ring") ?: true,
                                skipKey = call.argument<String>("skipKey") ?: ""
                            )
                        )
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }
                // Ringtone preview that does NOT touch the music player: music is ducked, not replaced.
                "previewSound" -> {
                    result.success(startPreview(resolveSound(call.argument<String>("sound") ?: "")))
                }
                "stopPreview" -> {
                    stopPreview()
                    result.success(true)
                }
                "rearmAlarms" -> {
                    // App started: make sure every stored alarm is armed, ring ones that
                    // are less than an hour late and report older ones as missed.
                    try { AlarmScheduler.rearmAll(this) } catch (_: Exception) {}
                    result.success(true)
                }
                "cancelAlarm" -> {
                    AlarmScheduler.cancel(this, call.argument<Int>("id") ?: 0)
                    result.success(true)
                }
                "stopAlarmSound" -> {
                    AlarmRingService.stop(this)
                    result.success(true)
                }
                "getLaunchRoute" -> {
                    val r = pendingAlarmRoute
                    pendingAlarmRoute = null
                    result.success(r)
                }
                "canScheduleExactAlarms" -> {
                    val am = getSystemService(Context.ALARM_SERVICE) as android.app.AlarmManager
                    result.success(Build.VERSION.SDK_INT < 31 || am.canScheduleExactAlarms())
                }

                // ───── songs stored on the device (MediaStore) ─────
                "getDeviceSongs" -> Thread {
                    val songs = try { queryDeviceSongs() } catch (_: Exception) { emptyList() }
                    runOnUiThread { result.success(songs) }
                }.start()

                "pickAudioFiles" -> {
                    pendingPickResult?.success(emptyList<Map<String, Any?>>())
                    pendingPickResult = result
                    val i = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "audio/*"
                        putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                    }
                    @Suppress("DEPRECATION")
                    startActivityForResult(i, REQ_PICK_AUDIO)
                }

                "getSongArtwork" -> {
                    val uri = call.argument<String>("uri")
                    Thread {
                        val bytes = try { loadArtwork(uri) } catch (_: Exception) { null }
                        runOnUiThread { result.success(bytes) }
                    }.start()
                }

                "requestVpnPermission" -> {
                    val prepare = VpnService.prepare(this)
                    if (prepare == null) {
                        result.success(true)
                    } else {
                        pendingVpnResult?.success(false)
                        pendingVpnResult = result
                        @Suppress("DEPRECATION")
                        startActivityForResult(prepare, REQ_VPN)
                    }
                }

                "setBlockedKeywords" -> {
                    val words = call.argument<List<String>>("keywords") ?: emptyList()
                    webPrefs().edit().putStringSet(WebsiteBlockVpnService.KEY_KEYWORDS, words.toSet()).apply()
                    result.success(true)
                }
                "setBlockedDomains" -> {
                    val domains = call.argument<List<String>>("domains") ?: emptyList()
                    webPrefs().edit().putStringSet(WebsiteBlockVpnService.KEY_DOMAINS, domains.toSet()).apply()
                    result.success(true)
                }

                "startWebsiteProtection" -> {
                    if (VpnService.prepare(this) != null) {
                        result.success(false) // consent missing: Dart must request it first
                    } else {
                        webPrefs().edit().putBoolean(WebsiteBlockVpnService.KEY_ACTIVE, true).apply()
                        ContextCompat.startForegroundService(this, Intent(this, WebsiteBlockVpnService::class.java))
                        result.success(true) // "requested" — Dart verifies via websiteStatus
                    }
                }

                "stopWebsiteProtection" -> {
                    webPrefs().edit().putBoolean(WebsiteBlockVpnService.KEY_ACTIVE, false).apply()
                    startService(
                        Intent(this, WebsiteBlockVpnService::class.java)
                            .setAction(WebsiteBlockVpnService.ACTION_STOP)
                    )
                    result.success(true)
                }

                "openVpnSettings" -> {
                    startActivity(Intent(Settings.ACTION_VPN_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    result.success(null)
                }

                // ───── session card (media-style notification) + queue ─────
                "showSession" -> {
                    try {
                        SessionUi.show(
                            this,
                            name = call.argument<String>("name") ?: "",
                            purposeLabel = call.argument<String>("purposeLabel") ?: "",
                            startedAt = (call.argument<Number>("startedAtMs") ?: 0).toLong(),
                            endAt = (call.argument<Number>("endAtMs") ?: 0).toLong(),
                            totalMs = (call.argument<Number>("totalMs") ?: 0).toLong(),
                            frozen = call.argument<Boolean>("frozen") ?: false,
                            frozenLeftMs = (call.argument<Number>("frozenLeftMs") ?: 0).toLong(),
                            route = call.argument<String>("route") ?: "/focus",
                            art = call.argument<ByteArray>("art")
                        )
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                "hideSession" -> {
                    try { SessionUi.hide(this, call.argument<Boolean>("advance") ?: false) } catch (_: Exception) {}
                    result.success(true)
                }
                "queueList" -> result.success(FocusQueue.list(this).map { it.toMap() })
                "queueAdd" -> result.success(FocusQueue.addRoute(this, call.argument<String>("route") ?: "/focus"))
                "queueRemove" -> {
                    FocusQueue.remove(this, call.argument<Int>("index") ?: -1)
                    result.success(true)
                }
                "queueClear" -> {
                    FocusQueue.clear(this)
                    result.success(true)
                }

                // ───── keep-alive guardian ─────
                "ensureGuardian" -> {
                    Guardian.ensure(this)
                    result.success(Guardian.isEnabled(this))
                }
                "setGuardian" -> {
                    Guardian.setEnabled(this, call.argument<Boolean>("enabled") ?: true)
                    result.success(true)
                }
                "guardianEnabled" -> result.success(Guardian.isEnabled(this))
                "hasAutostartSettings" -> result.success(hasAutostartSettings())
                "openAutostartSettings" -> result.success(openAutostartSettings())
                "openWellbeing" -> result.success(openWellbeing())
                "manufacturer" -> result.success(Build.MANUFACTURER.lowercase())

                else -> result.notImplemented()
            }
        }
    }

    /** Tries to open [i]; true if the phone accepted it. */
    private fun tryStart(i: Intent): Boolean = try {
        startActivity(i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        true
    } catch (_: Exception) {
        false
    }

    private fun isOppoFamily(): Boolean {
        val m = (Build.MANUFACTURER + " " + Build.BRAND).lowercase()
        return listOf("oppo", "realme", "oneplus", "oplus").any { m.contains(it) }
    }

    /**
     * Phone makers hide "auto-start / background activity" in their own private
     * screens whose names change between versions (Realme UI, ColorOS, HiOS ...).
     * Instead of trusting a fixed list only, this also SEARCHES the phone's own
     * system packages for a start-up / auto-launch screen and opens the first one
     * Android lets us open.
     */
    private fun findStartupScreen(): ComponentName? {
        val pm = packageManager
        val brandPrefixes = listOf(
            "com.coloros.", "com.oplus.", "com.oppo.", "com.realme.", "com.heytap.", "com.transsion.",
            "com.miui.", "com.xiaomi.", "com.vivo.", "com.iqoo.", "com.huawei.", "com.hihonor.",
            "com.samsung.", "com.asus.", "com.letv."
        )
        val words = listOf("startupapp", "autostart", "autolaunch", "startupmanage", "bgstartup", "startup", "bootstart")
        val hits = mutableListOf<Pair<Int, ComponentName>>()
        try {
            @Suppress("DEPRECATION")
            val pkgs = pm.getInstalledPackages(0).map { it.packageName }.filter { p -> brandPrefixes.any { p.startsWith(it) } }
            for (pkg in pkgs) {
                val info = try {
                    @Suppress("DEPRECATION")
                    pm.getPackageInfo(pkg, android.content.pm.PackageManager.GET_ACTIVITIES)
                } catch (_: Exception) { null } ?: continue
                for (ai in info.activities ?: continue) {
                    val n = ai.name.lowercase()
                    if (words.none { n.contains(it) } || n.contains("receiver") || n.contains("service")) continue
                    // Best first: a list of apps, then anything that looks like a start-up page.
                    val score = when {
                        n.contains("startupapplist") -> 0
                        n.contains("autostart") || n.contains("autolaunch") -> 1
                        n.contains("startupmanage") || n.contains("bgstartup") -> 2
                        else -> 3
                    } + (if (ai.exported) 0 else 5)
                    hits.add(score to ComponentName(ai.packageName, ai.name))
                }
            }
        } catch (_: Exception) {}
        for ((_, cn) in hits.sortedBy { it.first }) {
            if (tryStart(Intent().setComponent(cn))) return cn
        }
        return null
    }

    /**
     * Opens the page where this phone lets an app start by itself / run in the background.
     * Returns "<code>|<screen>": code 2 = the maker's own page, 1 = Android's battery
     * optimisation list, 0 = Godfident's App info page (Realme / Oppo: Battery usage
     * there holds "Allow auto launch" and "Allow background activity").
     */
    private val autostartCandidates = listOf(
        // Realme / Oppo / OnePlus (ColorOS, realme UI)
        "com.coloros.safecenter" to "com.coloros.safecenter.permission.startup.StartupAppListActivity",
        "com.coloros.safecenter" to "com.coloros.safecenter.startupapp.StartupAppListActivity",
        "com.oplus.battery" to "com.oplus.startupapp.view.StartupAppListActivity",
        "com.oplus.battery" to "com.oplus.battery.startupapp.StartupAppListActivity",
        "com.oppo.safe" to "com.oppo.safe.permission.startup.StartupAppListActivity",
        "com.oplus.battery" to "com.oplus.powermanager.fuelgaue.PowerUsageModelActivity",
        // Xiaomi / Redmi / Poco
        "com.miui.securitycenter" to "com.miui.permcenter.autostart.AutoStartManagementActivity",
        // Tecno / Infinix / itel (Transsion)
        "com.transsion.phonemaster" to "com.cyin.himgr.autostart.AutoStartActivity",
        "com.transsion.phonemaster" to "com.cyin.himgr.whitelist.view.WhiteListActivity",
        "com.transsion.phonemaster" to "com.transsion.phonemaster.MainActivity",
        // Vivo / iQOO
        "com.vivo.permissionmanager" to "com.vivo.permissionmanager.activity.BgStartUpManagerActivity",
        "com.vivo.permissionmanager" to "com.vivo.permissionmanager.activity.PurviewTabActivity",
        "com.iqoo.secure" to "com.iqoo.secure.ui.phoneoptimize.AddWhiteListActivity",
        "com.iqoo.secure" to "com.iqoo.secure.ui.phoneoptimize.BgStartUpManager",
        // Huawei / Honor
        "com.huawei.systemmanager" to "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity",
        "com.huawei.systemmanager" to "com.huawei.systemmanager.optimize.process.ProtectActivity",
        "com.hihonor.systemmanager" to "com.hihonor.systemmanager.startupmgr.ui.StartupNormalAppListActivity",
        // Samsung
        "com.samsung.android.lool" to "com.samsung.android.sm.ui.battery.BatteryActivity",
        "com.samsung.android.sm_cn" to "com.samsung.android.sm.ui.battery.BatteryActivity",
        // Asus / LeEco
        "com.asus.mobilemanager" to "com.asus.mobilemanager.autostart.AutoStartActivity",
        "com.asus.mobilemanager" to "com.asus.mobilemanager.powersaver.PowerSaverSettings",
        "com.letv.android.letvsafe" to "com.letv.android.letvsafe.AutobootManageActivity"
    )

    /** True only if this specific device actually has a recognized OEM autostart activity. */
    private fun hasAutostartSettings(): Boolean {
        for ((pkg, cls) in autostartCandidates) {
            val i = Intent().setClassName(pkg, cls)
            if (packageManager.resolveActivity(i, PackageManager.MATCH_DEFAULT_ONLY) != null) {
                return true
            }
        }
        return findStartupScreen() != null
    }

    /**
     * Opens the page where this phone lets an app start by itself / run in the background.
     * Returns "<code>|<screen>": code 2 = the maker's own page, 1 = Android's battery
     * optimisation list, 0 = Godfident's App info page.
     */
    private fun openAutostartSettings(): String {
        for ((pkg, cls) in autostartCandidates) {
            if (tryStart(Intent().setClassName(pkg, cls))) return "2|$pkg/$cls"
        }
        // Not in the fixed list (new phone or new software version): search the phone's own apps.
        findStartupScreen()?.let { return "2|${it.flattenToShortString()}" }

        val appInfo = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))
        if (isOppoFamily()) {
            tryStart(appInfo)
            return "0|appinfo"
        }
        val pm = getSystemService(Context.POWER_SERVICE) as? android.os.PowerManager
        if (pm != null && !pm.isIgnoringBatteryOptimizations(packageName)) {
            val req = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName"))
            if (tryStart(req)) return "1|battery_request"
        }
        if (tryStart(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))) return "1|battery"
        tryStart(appInfo)
        return "0|appinfo"
    }

    /** The phone's own app timers (Digital Wellbeing), if it has them. */
    private fun openWellbeing(): Boolean {
        for (pkg in listOf("com.google.android.apps.wellbeing", "com.android.settings.intelligence")) {
            val i = packageManager.getLaunchIntentForPackage(pkg)
            if (i != null && tryStart(i)) return true
        }
        return tryStart(Intent(Settings.ACTION_SETTINGS))
    }

    /** "raw:godfident_bell" -> android.resource:// URI of the bundled tone; anything else is used as is. */
    private var previewPlayer: android.media.MediaPlayer? = null
    private var previewFocus: android.media.AudioFocusRequest? = null

    private fun startPreview(uri: String): Boolean {
        stopPreview()
        if (uri.isEmpty()) return false
        return try {
            val attrs = android.media.AudioAttributes.Builder()
                .setUsage(android.media.AudioAttributes.USAGE_MEDIA)
                .setContentType(android.media.AudioAttributes.CONTENT_TYPE_MUSIC)
                .build()
            val am = getSystemService(Context.AUDIO_SERVICE) as android.media.AudioManager
            if (Build.VERSION.SDK_INT >= 26) {
                previewFocus = android.media.AudioFocusRequest.Builder(android.media.AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
                    .setAudioAttributes(attrs).build()
                am.requestAudioFocus(previewFocus!!)
            }
            val mp = android.media.MediaPlayer()
            mp.setAudioAttributes(attrs)
            mp.setDataSource(this, android.net.Uri.parse(uri))
            mp.isLooping = true
            mp.prepare()
            mp.start()
            previewPlayer = mp
            true
        } catch (_: Exception) {
            stopPreview()
            false
        }
    }

    private fun stopPreview() {
        try { previewPlayer?.stop() } catch (_: Exception) {}
        try { previewPlayer?.release() } catch (_: Exception) {}
        previewPlayer = null
        try {
            val am = getSystemService(Context.AUDIO_SERVICE) as android.media.AudioManager
            if (Build.VERSION.SDK_INT >= 26) previewFocus?.let { am.abandonAudioFocusRequest(it) }
        } catch (_: Exception) {}
        previewFocus = null
    }

    override fun onDestroy() {
        stopPreview()
        super.onDestroy()
    }

    private fun resolveSound(s: String): String {
        if (s.startsWith("raw:")) {
            val name = s.removePrefix("raw:")
            val id = resources.getIdentifier(name, "raw", packageName)
            if (id != 0) return "android.resource://$packageName/$id"
            return ""
        }
        return s
    }

    private fun sessionInfo(): Map<String, Any> {
        val p = focusPrefs()
        val endAt = p.getLong(FocusBlockingService.KEY_END_AT, 0L)
        val flagged = p.getBoolean(FocusBlockingService.KEY_SESSION_ACTIVE, false)
        val active = flagged && (endAt == 0L || endAt > System.currentTimeMillis())
        return mapOf(
            "active" to active,
            "endAtMs" to endAt,
            "allowOnly" to p.getBoolean(FocusBlockingService.KEY_ALLOW_ONLY, false),
            "attempts" to p.getInt(FocusBlockingService.KEY_BLOCKED_ATTEMPT_COUNT, 0)
        )
    }

    private fun websiteStatus(): Map<String, Any> {
        val p = webPrefs()
        val privateDns = try {
            Settings.Global.getString(contentResolver, "private_dns_mode") == "hostname"
        } catch (_: Exception) {
            false
        }
        return mapOf(
            "vpnPermissionGranted" to (VpnService.prepare(this) == null),
            "running" to WebsiteBlockVpnService.isRunning,
            "wanted" to p.getBoolean(WebsiteBlockVpnService.KEY_ACTIVE, false),
            "blockedLookups" to p.getInt(WebsiteBlockVpnService.KEY_BLOCKED_COUNT, 0),
            "privateDnsStrict" to privateDns,
            "totalQueries" to WebsiteBlockVpnService.totalQueries,
            "lastHost" to WebsiteBlockVpnService.lastHost,
            "lastError" to WebsiteBlockVpnService.lastError
        )
    }

    private fun hasUsageAccess(): Boolean {
        val appOps = getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
        val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            appOps.unsafeCheckOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, android.os.Process.myUid(), packageName)
        } else {
            @Suppress("DEPRECATION")
            appOps.checkOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, android.os.Process.myUid(), packageName)
        }
        return mode == AppOpsManager.MODE_ALLOWED
    }

    /** Real installed launchable apps (name, package, icon). Excludes Godfident itself. */
    private fun getInstalledLaunchableApps(): List<Map<String, Any?>> {
        val pm = packageManager
        val launcherIntent = Intent(Intent.ACTION_MAIN, null).addCategory(Intent.CATEGORY_LAUNCHER)
        return pm.queryIntentActivities(launcherIntent, 0)
            .mapNotNull { ri ->
                val pkg = ri.activityInfo.packageName
                if (pkg == packageName) return@mapNotNull null
                val icon: ByteArray? = try {
                    val bmp = ri.loadIcon(pm).toBitmap(64, 64)
                    val out = ByteArrayOutputStream()
                    bmp.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, out)
                    out.toByteArray()
                } catch (_: Exception) {
                    null
                }
                mapOf<String, Any?>(
                    "packageName" to pkg,
                    "label" to ri.loadLabel(pm).toString(),
                    "icon" to icon
                )
            }
            .distinctBy { it["packageName"] as String }
            .sortedBy { (it["label"] as String).lowercase() }
    }

    /** Real audio files on the phone, straight from Android's media database. */
    private fun queryDeviceSongs(): List<Map<String, Any?>> {
        val out = mutableListOf<Map<String, Any?>>()
        val collection = MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        val projection = arrayOf(
            MediaStore.Audio.Media._ID,
            MediaStore.Audio.Media.TITLE,
            MediaStore.Audio.Media.ARTIST,
            MediaStore.Audio.Media.ALBUM,
            MediaStore.Audio.Media.DURATION,
            MediaStore.Audio.Media.DATE_ADDED
        )
        // Real music only: skips ringtones/notification sounds and clips under 20 s.
        val selection = "${MediaStore.Audio.Media.IS_MUSIC} != 0 AND ${MediaStore.Audio.Media.DURATION} >= 20000"
        contentResolver.query(collection, projection, selection, null, "${MediaStore.Audio.Media.DATE_ADDED} DESC")?.use { c ->
            val idCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media._ID)
            val titleCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.TITLE)
            val artistCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.ARTIST)
            val albumCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.ALBUM)
            val durCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DURATION)
            val addedCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DATE_ADDED)
            while (c.moveToNext()) {
                val id = c.getLong(idCol)
                val artist = c.getString(artistCol)
                out.add(
                    mapOf(
                        "id" to id,
                        "uri" to ContentUris.withAppendedId(collection, id).toString(),
                        "title" to (c.getString(titleCol) ?: "Unknown"),
                        "artist" to (if (artist == null || artist == "<unknown>") "Unknown artist" else artist),
                        "album" to (c.getString(albumCol) ?: ""),
                        "durationMs" to c.getLong(durCol),
                        "addedSec" to c.getLong(addedCol)
                    )
                )
            }
        }
        return out
    }

    /** A file the person picked with the system file chooser: keep access to it and read its name + length. */
    private fun describePickedAudio(uri: Uri): Map<String, Any?>? {
        try {
            try {
                contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            } catch (_: Exception) {}
            var name = ""
            contentResolver.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) name = c.getString(0) ?: ""
            }
            var title = ""
            var artist = ""
            var dur = 0L
            try {
                val r = android.media.MediaMetadataRetriever()
                r.setDataSource(this, uri)
                title = r.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_TITLE) ?: ""
                artist = r.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_ARTIST) ?: ""
                dur = r.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
                r.release()
            } catch (_: Exception) {}
            if (title.isBlank()) title = name.substringBeforeLast('.').ifBlank { "Song" }
            return mapOf(
                "uri" to uri.toString(),
                "title" to title,
                "artist" to (if (artist.isBlank()) "Pinned file" else artist),
                "durationMs" to dur
            )
        } catch (_: Exception) {
            return null
        }
    }

    private fun loadArtwork(uri: String?): ByteArray? {
        if (uri == null || Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null
        val bmp = contentResolver.loadThumbnail(Uri.parse(uri), Size(160, 160), null)
        val stream = ByteArrayOutputStream()
        bmp.compress(android.graphics.Bitmap.CompressFormat.JPEG, 85, stream)
        return stream.toByteArray()
    }
}
