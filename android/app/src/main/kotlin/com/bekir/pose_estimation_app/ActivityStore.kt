package com.bekir.pose_estimation_app

import android.content.Context
import java.util.Calendar
import java.util.Locale
import org.json.JSONObject

class ActivityStore(context: Context) {
    private val preferences =
        context.applicationContext.getSharedPreferences("daily_activity", Context.MODE_PRIVATE)

    var enabled: Boolean
        get() = preferences.getBoolean("enabled", false)
        set(value) = preferences.edit().putBoolean("enabled", value).apply()

    fun limits(): Map<String, Int> {
        val json = JSONObject(preferences.getString("limits", null) ?: "{}")
        return json.keys().asSequence().associateWith { json.getInt(it) }
    }

    fun setLimit(packageName: String, minutes: Int?) {
        val limits = limits().toMutableMap()
        if (minutes == null) limits.remove(packageName) else limits[packageName] = minutes
        preferences.edit().putString("limits", JSONObject(limits as Map<*, *>).toString()).apply()
    }

    fun steps(day: String): Int = preferences.getInt("steps_$day", 0)

    fun pushUps(day: String): Int = preferences.getInt("pushUps_$day", 0)

    fun spentMs(day: String): Long = preferences.getLong("spent_$day", 0)

    fun emergencyUsed(day: String): Boolean = preferences.getBoolean("emergency_$day", false)

    fun earnedMinutes(day: String): Int =
        ActivityRules.earnedMinutes(steps(day), pushUps(day), emergencyUsed(day))

    fun addSpent(day: String, elapsedMs: Long) {
        preferences.edit().putLong("spent_$day", spentMs(day) + elapsedMs).apply()
    }

    fun useEmergency(day: String) {
        preferences.edit().putBoolean("emergency_$day", true).apply()
    }

    fun addPushUps(sessionId: String, reps: Int) {
        val day = dayKey()
        val sessions = preferences.getStringSet("sessions_$day", null).orEmpty()
        if (sessionId in sessions) return
        preferences.edit()
            .putStringSet("sessions_$day", sessions + sessionId)
            .putInt("pushUps_$day", pushUps(day) + reps)
            .apply()
    }

    fun recordStepCounter(value: Long, now: Long) {
        if (!enabled) return
        val day = dayKey()
        val previousAt = preferences.getLong("counterAt", 0)
        val delta = ActivityRules.stepDelta(
            previous = preferences.getLong("counter", -1),
            value = value,
            sameDay = preferences.getString("counterDay", null) == day,
            gapMs = now - previousAt,
        )
        preferences.edit()
            .putLong("counter", value)
            .putLong("counterAt", now)
            .putString("counterDay", day)
            .putInt("steps_$day", steps(day) + delta.toInt())
            .apply()
    }

    fun removeOldDays() {
        val oldest = dayKey(-KEPT_DAYS)
        val editor = preferences.edit()
        preferences.all.keys
            .filter { it.contains('_') && it.substringAfterLast('_') < oldest }
            .forEach { editor.remove(it) }
        editor.apply()
    }

    fun clear() {
        preferences.edit().clear().commit()
    }

    companion object {
        private const val KEPT_DAYS = 30

        fun startOfDay(offset: Int = 0): Long = calendar(offset).timeInMillis

        fun dayKey(offset: Int = 0): String {
            val calendar = calendar(offset)
            return String.format(
                Locale.US,
                "%04d-%02d-%02d",
                calendar.get(Calendar.YEAR),
                calendar.get(Calendar.MONTH) + 1,
                calendar.get(Calendar.DAY_OF_MONTH),
            )
        }

        private fun calendar(offset: Int): Calendar = Calendar.getInstance().apply {
            set(Calendar.HOUR_OF_DAY, 0)
            set(Calendar.MINUTE, 0)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
            add(Calendar.DAY_OF_MONTH, offset)
        }
    }
}
