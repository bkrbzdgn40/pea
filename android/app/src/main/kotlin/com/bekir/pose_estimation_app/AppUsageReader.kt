package com.bekir.pose_estimation_app

import android.app.AppOpsManager
import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Process
import android.provider.Settings
import android.telecom.TelecomManager

class AppUsageReader(private val context: Context) {
    private val packages = context.packageManager
    private val manager =
        context.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager

    fun hasAccess(): Boolean {
        val appOps = context.getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
        @Suppress("DEPRECATION")
        val mode = appOps.checkOpNoThrow(
            AppOpsManager.OPSTR_GET_USAGE_STATS,
            Process.myUid(),
            context.packageName,
        )
        return mode == AppOpsManager.MODE_ALLOWED
    }

    fun feed(tracker: ForegroundTracker, from: Long, to: Long) {
        val events = manager.queryEvents(from, to) ?: return
        val event = UsageEvents.Event()
        while (events.hasNextEvent()) {
            events.getNextEvent(event)
            tracker.onEvent(event.eventType, event.packageName, event.timeStamp)
        }
    }

    fun trackerAt(time: Long): ForegroundTracker {
        val tracker = ForegroundTracker()
        feed(tracker, time - LEAD_IN_MS, time)
        tracker.takeTotals(time)
        return tracker
    }

    fun dailyUsage(completedDays: Int): Map<String, Map<String, Long>> {
        val ignored = setOf(context.packageName, "com.android.systemui", homePackage())
        val tracker = trackerAt(ActivityStore.startOfDay(-completedDays))
        return (-completedDays..0).associate { offset ->
            val start = ActivityStore.startOfDay(offset)
            val end = minOf(ActivityStore.startOfDay(offset + 1), System.currentTimeMillis())
            feed(tracker, start, end)
            ActivityStore.dayKey(offset) to tracker.takeTotals(end).filterKeys { it !in ignored }
        }
    }

    fun label(packageName: String): String = try {
        packages.getApplicationLabel(packages.getApplicationInfo(packageName, 0)).toString()
    } catch (_: PackageManager.NameNotFoundException) {
        packageName
    }

    fun essentialPackages(): Set<String> {
        val telecom = context.getSystemService(Context.TELECOM_SERVICE) as? TelecomManager
        return setOfNotNull(
            telecom?.defaultDialerPackage,
            resolve(Intent(Settings.ACTION_SETTINGS)),
            homePackage(),
            context.packageName,
        )
    }

    private fun homePackage(): String? =
        resolve(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME))

    private fun resolve(intent: Intent): String? =
        packages.resolveActivity(intent, PackageManager.MATCH_DEFAULT_ONLY)
            ?.activityInfo
            ?.packageName

    private companion object {
        const val LEAD_IN_MS = 3 * 60 * ActivityRules.MINUTE_MS
    }
}
