package com.bekir.pose_estimation_app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlin.concurrent.thread

class DailyActivityChannel(
    private val activity: Activity,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {
    private val store = ActivityStore(activity)
    private val usage = AppUsageReader(activity.applicationContext)

    init {
        MethodChannel(messenger, "pea/daily_activity").setMethodCallHandler(this)
        if (store.enabled) DailyActivityService.start(activity)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "load" -> {
                load(call.arguments as Int, result)
                return
            }
            "setEnabled" -> setEnabled(call.arguments as Boolean)
            "setLimit" -> store.setLimit(call.argument<String>("package")!!, call.argument<Int>("minutes"))
            "recordPushUps" ->
                store.addPushUps(call.argument<String>("sessionId")!!, call.argument<Int>("reps")!!)
            "openUsageAccess" ->
                activity.startActivity(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS))
            "openOverlayAccess" -> activity.startActivity(
                Intent(
                    Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                    Uri.parse("package:${activity.packageName}"),
                ),
            )
            "clear" -> {
                setEnabled(false)
                store.clear()
            }
            else -> {
                result.notImplemented()
                return
            }
        }
        result.success(null)
    }

    private fun setEnabled(enabled: Boolean) {
        store.enabled = enabled
        if (enabled) DailyActivityService.start(activity) else DailyActivityService.stop(activity)
    }

    private fun load(days: Int, result: MethodChannel.Result) {
        thread {
            try {
                val snapshot = snapshot(days)
                activity.runOnUiThread { result.success(snapshot) }
            } catch (error: RuntimeException) {
                activity.runOnUiThread { result.error("load_failed", error.message, null) }
            }
        }
    }

    private fun snapshot(days: Int): Map<String, Any> {
        val today = ActivityStore.dayKey()
        val hasUsageAccess = usage.hasAccess()
        val daily = if (hasUsageAccess) usage.dailyUsage(days) else emptyMap()
        val limits = store.limits()
        val essential = usage.essentialPackages()
        val packages = daily.values.flatMapTo(HashSet(limits.keys)) { it.keys }
        return mapOf(
            "usageAccess" to hasUsageAccess,
            "overlayAccess" to Settings.canDrawOverlays(activity),
            "enabled" to store.enabled,
            "steps" to store.steps(today),
            "pushUps" to store.pushUps(today),
            "extraMinutes" to store.extraMinutes(today),
            "spentMinutes" to (store.spentMs(today) / ActivityRules.MINUTE_MS).toInt(),
            "limits" to limits,
            "days" to daily.map { (date, apps) -> mapOf("date" to date, "apps" to apps) },
            "apps" to packages.associateWith {
                mapOf("label" to usage.label(it), "canLimit" to (it !in essential))
            },
        )
    }
}
