package com.example.godfident_flutter

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Channel `com.godfident/sos`: settings, permission status and the confirmed-SOS hand-off for the unified
 * floating Godfident Focus button (see SosService.kt, SosNotification.kt, SosPrefs.kt).
 *
 * It only reads and changes Godfident's own SOS switches and opens Android's own settings pages. It collects
 * nothing about the screen, other apps or browsing, and contacts nobody.
 * Registered from MainActivity.configureFlutterEngine, like the other plugins.
 */
class SosPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL = "com.godfident/sos"
    }

    private var ctx: Context? = null
    private var channel: MethodChannel? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        ctx = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also { it.setMethodCallHandler(this) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        ctx = null
    }

    private fun start(c: Context, i: Intent) {
        c.startActivity(i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val c = ctx ?: return result.error("no_context", "Not attached", null)
        try {
            when (call.method) {
                "status" -> result.success(status(c))

                // The switch only records what the person WANTS. The button appears once Android allows it.
                "setButtonEnabled" -> {
                    val on = call.argument<Boolean>("enabled") ?: false
                    SosPrefs.setButtonEnabled(c, on)
                    if (on) SosPrefs.setHiddenUntil(c, 0L)
                    SosService.applyPrefs(c)
                    result.success(if (on && !SosService.canDraw(c)) "needs_permission" else "ok")
                }

                // Android's own "Display over other apps" page for Godfident (the supported permission flow).
                "requestOverlayPermission" -> {
                    try {
                        start(c, Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:${c.packageName}")))
                    } catch (_: Throwable) {
                        start(c, Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${c.packageName}")))
                    }
                    result.success(true)
                }

                "hideFor" -> {
                    val minutes = (call.argument<Number>("minutes") ?: 60).toLong().coerceIn(1L, 24L * 60L)
                    SosPrefs.setHiddenUntil(c, System.currentTimeMillis() + minutes * 60_000L)
                    SosService.applyPrefs(c)
                    result.success(true)
                }

                "showNow" -> {
                    SosPrefs.setHiddenUntil(c, 0L)
                    SosService.applyPrefs(c)
                    result.success(true)
                }

                "resetPosition" -> {
                    SosPrefs.resetPosition(c)
                    SosService.applyPrefs(c)
                    result.success(true)
                }

                // Re-reads the settings and starts / repairs the button if it is wanted (e.g. after returning from Android settings).
                "refresh" -> {
                    SosService.restoreIfWanted(c)
                    result.success(true)
                }

                // True once per confirmed SOS. Reading it clears it, so one YES can start at most one session.
                "consumePending" -> {
                    val was = SosPrefs.consumePending(c)
                    SosNotification.cancelPrompt(c)
                    result.success(was)
                }

                else -> result.notImplemented()
            }
        } catch (e: Throwable) {
            result.error("sos_error", e.javaClass.simpleName, null)
        }
    }

    private fun status(c: Context): Map<String, Any?> = mapOf(
        "overlayGranted" to SosService.canDraw(c),
        "buttonEnabled" to SosPrefs.buttonEnabled(c),
        "buttonRunning" to (SosService.isRunning && SosService.buttonShowing),
        "hiddenUntilMs" to SosPrefs.hiddenUntil(c),
        "lastError" to SosPrefs.lastError(c)
    )
}
