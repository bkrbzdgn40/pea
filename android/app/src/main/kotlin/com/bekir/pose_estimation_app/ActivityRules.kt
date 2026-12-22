package com.bekir.pose_estimation_app

class ForegroundTracker {
    private val totals = HashMap<String, Long>()
    private var since = 0L
    var current: String? = null
        private set

    fun onEvent(type: Int, packageName: String?, time: Long) {
        when (type) {
            ACTIVITY_RESUMED -> {
                advance(time)
                current = packageName
            }
            ACTIVITY_PAUSED -> if (packageName == current) {
                advance(time)
                current = null
            }
            SCREEN_NON_INTERACTIVE, DEVICE_SHUTDOWN -> {
                advance(time)
                current = null
            }
        }
    }

    fun advance(time: Long) {
        current?.let { totals[it] = usedBy(it) + (time - since).coerceAtLeast(0) }
        since = maxOf(since, time)
    }

    fun usedBy(packageName: String): Long = totals[packageName] ?: 0L

    fun takeTotals(time: Long): Map<String, Long> {
        advance(time)
        return HashMap(totals).also { totals.clear() }
    }

    private companion object {
        const val ACTIVITY_RESUMED = 1
        const val ACTIVITY_PAUSED = 2
        const val SCREEN_NON_INTERACTIVE = 16
        const val DEVICE_SHUTDOWN = 26
    }
}

object ActivityRules {
    const val MINUTE_MS = 60_000L
    const val MAX_EXTENSIONS = 3
    private const val FREE_STEPS = 4_000
    private const val STEPS_PER_REWARD = 1_000
    private const val PUSH_UPS_PER_REWARD = 10
    private const val REWARD_MINUTES = 5
    private const val MAX_EARNED_MINUTES = 30
    private const val EXTENSION_MINUTES = 10
    private const val MAX_STEP_GAP_MS = 2 * 60 * MINUTE_MS

    fun extraMinutes(steps: Int, pushUps: Int, extensions: Int): Int {
        val walking = (steps - FREE_STEPS).coerceAtLeast(0) / STEPS_PER_REWARD
        val exercise = pushUps / PUSH_UPS_PER_REWARD
        val earned = ((walking + exercise) * REWARD_MINUTES).coerceAtMost(MAX_EARNED_MINUTES)
        return earned + extensions * EXTENSION_MINUTES
    }

    fun isBlocked(usedMs: Long, limitMinutes: Int, spentMs: Long, extraMinutes: Int): Boolean =
        usedMs >= limitMinutes * MINUTE_MS && spentMs >= extraMinutes * MINUTE_MS

    fun stepDelta(previous: Long, value: Long, sameDay: Boolean, gapMs: Long): Long = when {
        previous < 0 -> 0
        value < previous -> value
        !sameDay && gapMs > MAX_STEP_GAP_MS -> 0
        else -> value - previous
    }
}
