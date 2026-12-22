package com.bekir.pose_estimation_app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.graphics.Color
import android.graphics.PixelFormat
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.provider.Settings
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView

class DailyActivityService : Service(), SensorEventListener {
    private val handler = Handler(Looper.getMainLooper())
    private lateinit var store: ActivityStore
    private lateinit var usage: AppUsageReader
    private lateinit var sensors: SensorManager
    private lateinit var windows: WindowManager
    private var tracker = ForegroundTracker()
    private var trackedDay = ""
    private var trackedUntil = 0L
    private var blockView: View? = null
    private var blockedPackage: String? = null

    private val poll = object : Runnable {
        override fun run() {
            checkForegroundApp()
            handler.postDelayed(this, POLL_MS)
        }
    }

    private val screenReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == Intent.ACTION_SCREEN_ON) startPolling() else stopPolling()
        }
    }

    override fun onCreate() {
        super.onCreate()
        store = ActivityStore(this)
        usage = AppUsageReader(this)
        sensors = getSystemService(Context.SENSOR_SERVICE) as SensorManager
        windows = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        val filter = IntentFilter(Intent.ACTION_SCREEN_ON)
        filter.addAction(Intent.ACTION_SCREEN_OFF)
        registerReceiver(screenReceiver, filter)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        showNotification()
        if (!store.enabled) {
            stopSelf()
            return START_NOT_STICKY
        }
        store.removeOldDays()
        sensors.unregisterListener(this)
        sensors.getDefaultSensor(Sensor.TYPE_STEP_COUNTER)?.let {
            sensors.registerListener(this, it, SensorManager.SENSOR_DELAY_NORMAL, STEP_LATENCY_US)
        }
        startPolling()
        return START_STICKY
    }

    override fun onDestroy() {
        stopPolling()
        sensors.unregisterListener(this)
        unregisterReceiver(screenReceiver)
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onSensorChanged(event: SensorEvent) {
        store.recordStepCounter(event.values[0].toLong(), System.currentTimeMillis())
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit

    private fun startPolling() {
        handler.removeCallbacks(poll)
        handler.post(poll)
    }

    private fun stopPolling() {
        handler.removeCallbacks(poll)
        hideBlock()
    }

    private fun checkForegroundApp() {
        val limits = store.limits()
        if (limits.isEmpty() || !usage.hasAccess()) {
            trackedDay = ""
            hideBlock()
            return
        }

        val now = System.currentTimeMillis() - EVENT_LAG_MS
        val day = ActivityStore.dayKey()
        val isFirstCheck = day != trackedDay
        if (isFirstCheck) {
            val start = ActivityStore.startOfDay()
            tracker = usage.trackerAt(start)
            trackedDay = day
            trackedUntil = start
        }
        if (now <= trackedUntil) return
        val elapsed = if (isFirstCheck) 0 else minOf(now - trackedUntil, MAX_CHARGE_MS)
        usage.feed(tracker, trackedUntil, now)
        tracker.advance(now)
        trackedUntil = now

        val current = tracker.current
        val limit = limits[current]
        if (current == null || limit == null) {
            hideBlock()
            return
        }

        val used = tracker.usedBy(current)
        val isOverLimit = used >= limit * ActivityRules.MINUTE_MS
        if (isOverLimit && blockView == null) store.addSpent(day, elapsed)
        val isBlocked = ActivityRules.isBlocked(
            usedMs = used,
            limitMinutes = limit,
            spentMs = store.spentMs(day),
            extraMinutes = store.extraMinutes(day),
        )
        if (isBlocked) showBlock(current, day) else hideBlock()
    }

    private fun showBlock(packageName: String, day: String) {
        if (blockedPackage == packageName || !Settings.canDrawOverlays(this)) return
        hideBlock()

        val padding = (24 * resources.displayMetrics.density).toInt()
        val layout = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setPadding(padding, padding, padding, padding)
            setBackgroundColor(Color.BLACK)
            isClickable = true
        }
        layout.addView(text(getString(R.string.block_title, usage.label(packageName)), 24f))
        layout.addView(text(getString(R.string.block_message), 16f))
        val extensionsLeft = ActivityRules.MAX_EXTENSIONS - store.extensions(day)
        if (extensionsLeft > 0) {
            layout.addView(
                button(getString(R.string.block_extend, extensionsLeft)) {
                    store.addExtension(day)
                    hideBlock()
                },
            )
        }
        layout.addView(
            button(getString(R.string.block_open_app)) {
                packageManager.getLaunchIntentForPackage(this.packageName)?.let {
                    startActivity(it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                }
            },
        )
        layout.addView(
            button(getString(R.string.block_home)) {
                startActivity(
                    Intent(Intent.ACTION_MAIN)
                        .addCategory(Intent.CATEGORY_HOME)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                )
            },
        )

        @Suppress("DEPRECATION")
        val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            WindowManager.LayoutParams.TYPE_PHONE
        }
        windows.addView(
            layout,
            WindowManager.LayoutParams(
                WindowManager.LayoutParams.MATCH_PARENT,
                WindowManager.LayoutParams.MATCH_PARENT,
                type,
                0,
                PixelFormat.OPAQUE,
            ),
        )
        blockView = layout
        blockedPackage = packageName
    }

    private fun hideBlock() {
        blockView?.let { windows.removeView(it) }
        blockView = null
        blockedPackage = null
    }

    private fun text(value: String, size: Float): TextView = TextView(this).apply {
        text = value
        textSize = size
        gravity = Gravity.CENTER
        setTextColor(Color.WHITE)
        val padding = (12 * resources.displayMetrics.density).toInt()
        setPadding(0, padding, 0, padding)
    }

    private fun button(label: String, onClick: () -> Unit): Button = Button(this).apply {
        text = label
        setOnClickListener { onClick() }
    }

    private fun showNotification() {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID,
                    getString(R.string.daily_activity),
                    NotificationManager.IMPORTANCE_LOW,
                ),
            )
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val notification = builder
            .setSmallIcon(R.drawable.ic_daily_activity)
            .setContentTitle(getString(R.string.daily_activity))
            .setContentText(getString(R.string.daily_activity_running))
            .setContentIntent(
                PendingIntent.getActivity(
                    this,
                    0,
                    packageManager.getLaunchIntentForPackage(packageName),
                    PendingIntent.FLAG_IMMUTABLE,
                ),
            )
            .setOngoing(true)
            .build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    companion object {
        private const val CHANNEL_ID = "daily_activity"
        private const val NOTIFICATION_ID = 4201
        private const val POLL_MS = 1_000L
        private const val EVENT_LAG_MS = 1_000L
        private const val MAX_CHARGE_MS = 5_000L
        private const val STEP_LATENCY_US = 5_000_000

        fun start(context: Context) {
            val intent = Intent(context, DailyActivityService::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, DailyActivityService::class.java))
        }
    }
}

class DailyActivityBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val isRestart = intent.action == Intent.ACTION_BOOT_COMPLETED ||
            intent.action == Intent.ACTION_MY_PACKAGE_REPLACED
        if (isRestart && ActivityStore(context).enabled) DailyActivityService.start(context)
    }
}
