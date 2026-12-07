package io.github.mjyoke1111.dsh_feather.runtime

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.drawable.Icon
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import io.github.mjyoke1111.dsh_feather.MainActivity
import io.github.mjyoke1111.dsh_feather.R

/**
 * Foreground service keeping the on-device DSH Node.js engine alive while
 * active, refreshing `/etc/resolv.conf` on network changes, and owning the
 * partial CPU WakeLock (`DSHFeather:ActiveTurn`) strictly gated by [WakeLockPolicy].
 */
class FeatherDshService : Service() {

    private val wakeLockLock = Any()
    private var wakeLock: PowerManager.WakeLock? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private val wakeLockRenewRunnable = Runnable {
        if (activeInstance !== this) return@Runnable
        val controller = FeatherRuntimeController.get(this)
        if (controller.shouldHoldWakeLock()) {
            controller.renewWakeLockIfNeeded()
            reconcileWakeLock()
        } else {
            releaseWakeLock()
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                desiredForeground = false
                currentStatusText = STOPPING_NOTIFICATION_TEXT
                // Keep foreground notification visible until controller.stop() finishes teardown
                // off the UI thread, then stop foreground and self cleanly.
                ensureChannel(this)
                startForegroundCompat(buildNotification(this))
                releaseWakeLock()
                unregisterNetworkCallback()
                val service = this
                FeatherRuntimeController.get(this).stop(
                    onStopped = {
                        mainHandler.post {
                            if (!desiredForeground) {
                                if (activeInstance === service) activeInstance = null
                                service.stopForegroundCompat()
                                service.stopSelf(startId)
                            }
                        }
                    },
                )
                return START_NOT_STICKY
            }
            ACTION_START, null -> {
                ensureChannel(this)
                startForegroundCompat(buildNotification(this))
                if (!desiredForeground) {
                    releaseWakeLock()
                    unregisterNetworkCallback()
                    if (activeInstance === this) activeInstance = null
                    stopForegroundCompat()
                    stopSelf()
                    return START_NOT_STICKY
                }
                activeInstance = this
                registerNetworkCallback()
                reconcileWakeLock()
                return START_NOT_STICKY
            }
            else -> {
                reconcileWakeLock()
                return START_NOT_STICKY
            }
        }
    }

    override fun onDestroy() {
        if (activeInstance === this) activeInstance = null
        unregisterNetworkCallback()
        releaseWakeLock()
        super.onDestroy()
    }

    internal fun reconcileWakeLock() {
        val want = FeatherRuntimeController.get(this).shouldHoldWakeLock()
        synchronized(wakeLockLock) {
            if (want) {
                val current = wakeLock
                if (current != null && current.isHeld) {
                    current.acquire(WAKELOCK_TIMEOUT_MS)
                } else {
                    val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                    wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, WAKELOCK_TAG).apply {
                        setReferenceCounted(false)
                        acquire(WAKELOCK_TIMEOUT_MS)
                    }
                }
                scheduleWakeLockRenewal()
            } else {
                cancelWakeLockRenewal()
                wakeLock?.let { if (it.isHeld) it.release() }
                wakeLock = null
            }
        }
    }

    private fun releaseWakeLock() {
        synchronized(wakeLockLock) {
            cancelWakeLockRenewal()
            wakeLock?.let { if (it.isHeld) it.release() }
            wakeLock = null
        }
    }

    private fun scheduleWakeLockRenewal() {
        mainHandler.removeCallbacks(wakeLockRenewRunnable)
        mainHandler.postDelayed(wakeLockRenewRunnable, WAKELOCK_RENEW_INTERVAL_MS)
    }

    private fun cancelWakeLockRenewal() {
        mainHandler.removeCallbacks(wakeLockRenewRunnable)
    }

    private fun startForegroundCompat(notification: Notification) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun stopForegroundCompat() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
    }

    private fun registerNetworkCallback() {
        if (networkCallback != null) return
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) {
                val rootfs = FeatherRuntimeDownloader.rootfsDir(applicationContext)
                if (rootfs.isDirectory) {
                    FeatherRuntimeDownloader.refreshResolvConf(
                        applicationContext,
                        rootfs,
                        linkProperties.dnsServers,
                    )
                }
            }
        }
        if (runCatching { cm.registerDefaultNetworkCallback(callback) }.isSuccess) {
            networkCallback = callback
        }
    }

    private fun unregisterNetworkCallback() {
        val callback = networkCallback ?: return
        networkCallback = null
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        runCatching { cm.unregisterNetworkCallback(callback) }
    }

    companion object {
        const val ACTION_START = "io.github.mjyoke1111.dsh_feather.ACTION_START"
        const val ACTION_STOP = "io.github.mjyoke1111.dsh_feather.ACTION_STOP"

        private const val CHANNEL_ID = "dsh_feather_runtime"
        private const val NOTIFICATION_ID = 3080
        private const val WAKELOCK_TAG = "DSHFeather:ActiveTurn"
        private const val WAKELOCK_TIMEOUT_MS = WakeLockPolicy.DEFAULT_TIMEOUT_MS
        private const val WAKELOCK_RENEW_INTERVAL_MS = WakeLockPolicy.DEFAULT_RENEW_THRESHOLD_MS
        private const val NOTIFICATION_TEXT = "DSH Feather · Local engine active"
        private const val STOPPING_NOTIFICATION_TEXT = "DSH Feather · Stopping local engine..."

        private val mainHandler = Handler(Looper.getMainLooper())
        @Volatile private var activeInstance: FeatherDshService? = null
        @Volatile private var desiredForeground: Boolean = false
        @Volatile private var currentStatusText: String = NOTIFICATION_TEXT
        @Volatile private var channelCreated: Boolean = false

        fun startForegroundEngine(
            context: Context,
            statusText: String = NOTIFICATION_TEXT,
        ) {
            currentStatusText = statusText
            desiredForeground = true
            val app = context.applicationContext
            val intent = Intent(app, FeatherDshService::class.java).setAction(ACTION_START)
            runCatching {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    app.startForegroundService(intent)
                } else {
                    app.startService(intent)
                }
            }
        }

        fun stopForegroundEngine(context: Context) {
            desiredForeground = false
            val app = context.applicationContext
            activeInstance?.let { service ->
                mainHandler.post {
                    if (desiredForeground) return@post
                    service.releaseWakeLock()
                    service.unregisterNetworkCallback()
                    if (activeInstance === service) activeInstance = null
                    service.stopForegroundCompat()
                    service.stopSelf()
                }
                return
            }
            runCatching { app.stopService(Intent(app, FeatherDshService::class.java)) }
        }

        fun syncWakeLock(context: Context) {
            val service = activeInstance ?: return
            if (Looper.myLooper() == Looper.getMainLooper()) {
                service.reconcileWakeLock()
            } else {
                mainHandler.post { activeInstance?.reconcileWakeLock() }
            }
        }

        fun updateNotification(
            context: Context,
            statusText: String = NOTIFICATION_TEXT,
        ) {
            currentStatusText = statusText
            if (activeInstance == null) return
            val app = context.applicationContext
            mainHandler.post {
                if (activeInstance == null) return@post
                ensureChannel(app)
                val nm = app.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                nm.notify(NOTIFICATION_ID, buildNotification(app))
            }
        }

        private fun ensureChannel(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || channelCreated) return
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val channel = NotificationChannel(
                CHANNEL_ID,
                "DSH Feather Runtime",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "Keeps the local DeepSeek Harness engine active in the background"
                setShowBadge(false)
            }
            nm.createNotificationChannel(channel)
            channelCreated = true
        }

        private fun buildNotification(context: Context): Notification {
            val openApp = PendingIntent.getActivity(
                context,
                0,
                Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            val stopIntent = PendingIntent.getService(
                context,
                1,
                Intent(context, FeatherDshService::class.java).setAction(ACTION_STOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(context, CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context)
            }
            return builder
                .setSmallIcon(R.drawable.ic_stat_dsh)
                .setContentTitle("DSH Feather")
                .setContentText(currentStatusText)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setContentIntent(openApp)
                .addAction(Notification.Action.Builder(null as Icon?, "Stop", stopIntent).build())
                .build()
        }
    }
}
