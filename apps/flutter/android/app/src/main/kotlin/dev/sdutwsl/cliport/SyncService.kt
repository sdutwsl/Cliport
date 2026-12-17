package dev.sdutwsl.cliport

import android.app.ActivityManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import dev.sdutwsl.cliport.KeyboardBridge.command
import dev.sdutwsl.cliport.KeyboardBridge.request
import org.json.JSONObject
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * Own the peer connection independently of the Flutter activity. The service
 * never reads the system clipboard. It can write a newly received text item
 * when the user has separately allowed this.
 */
class SyncService : Service() {
    companion object {
        private const val CHANNEL = "device-connection"
        private const val NOTICE = 1001
        private const val STOP = "dev.sdutwsl.cliport.STOP_BACKGROUND"
        private const val PAUSE = "dev.sdutwsl.cliport.PAUSE"
        private const val RESUME = "dev.sdutwsl.cliport.RESUME"

        // Keep all engine lifecycle requests in order. The event wait uses a
        // separate worker so neither Android's main thread nor pause is blocked.
        private val lifecycle = Executors.newSingleThreadScheduledExecutor()
        @Volatile var resumed = false
        @Volatile var keyboardVisible = false
        @Volatile private var suspended = false
        @Volatile private var starting = false
        @Volatile private var running = false
        @Volatile private var warning: String? = null
        @Volatile private var applied: String? = null
        private fun prefs(context: Context) = context.getSharedPreferences("sync-service", MODE_PRIVATE)
        private fun enabled(context: Context) = prefs(context).getBoolean("enabled", false)

        fun state(context: Context): Map<String, Any?> {
            val notices = context.getSystemService(NotificationManager::class.java)
            val restricted = Build.VERSION.SDK_INT >= 28 &&
                context.getSystemService(ActivityManager::class.java)?.isBackgroundRestricted == true
            val channelMuted = Build.VERSION.SDK_INT >= 26 &&
                notices?.getNotificationChannel(CHANNEL)?.importance == NotificationManager.IMPORTANCE_NONE
            return mapOf(
                "enabled" to enabled(context),
                "starting" to starting,
                "running" to running,
                "notifications" to (notices?.areNotificationsEnabled() == true && !channelMuted),
                "restricted" to restricted,
                "powerSave" to (context.getSystemService(PowerManager::class.java)?.isPowerSaveMode == true),
                "applied" to applied,
                "warning" to warning
            )
        }

        fun setEnabled(context: Context, enable: Boolean) {
            val intent = Intent(context, SyncService::class.java)
            warning = null
            prefs(context).edit().putBoolean("enabled", enable).apply()
            if (!enable) {
                starting = false
                context.stopService(intent)
                releaseIfIdle(context.applicationContext)
                return
            }
            starting = !running
            try {
                if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(intent)
                else context.startService(intent)
            } catch (error: Exception) {
                starting = false
                prefs(context).edit().putBoolean("enabled", false).apply()
                warning = "系统拒绝启动后台服务，请在前台重试"
                throw error
            }
        }

        fun releaseIfIdle(context: Context) {
            lifecycle.schedule({
                // A visible keyboard is another user of the same engine.
                // Closing the activity alone must not interrupt the panel.
                if (!resumed && !keyboardVisible && !enabled(context)) {
                    suspended = true
                    runCatching { request(command("stop")) }
                }
            }, 1, TimeUnit.SECONDS)
        }

        fun restoreIfNeeded(context: Context) {
            lifecycle.execute {
                if (suspended && resumed) {
                    runCatching { request(KeyboardBridge.start(context)) }
                        .onSuccess { suspended = false }
                }
            }
        }
    }

    private var multicast: WifiManager.MulticastLock? = null
    private val monitor = Executors.newSingleThreadExecutor()
    @Volatile private var live = false
    @Volatile private var writeText = false
    private var lastNotice: String? = null
    private val network = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) = changed()
        override fun onLost(network: Network) = changed()
        fun changed() {
            lifecycle.execute {
                if (live) runCatching { request(command("network_changed")) }
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        if (Build.VERSION.SDK_INT >= 26) {
            getSystemService(NotificationManager::class.java)?.createNotificationChannel(
                NotificationChannel(CHANNEL, "后台设备连接", NotificationManager.IMPORTANCE_LOW)
            )
        }
    }

    @Suppress("DEPRECATION")
    private fun notification(label: String, paused: Boolean): Notification {
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        fun action(key: String) = PendingIntent.getService(
            this, 0, Intent(this, SyncService::class.java).setAction(key), flags
        )
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL)
            else Notification.Builder(this).setPriority(Notification.PRIORITY_LOW)
        if (Build.VERSION.SDK_INT >= 31) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return builder.setContentTitle("Cliport")
            .setContentText(label)
            .setSmallIcon(R.drawable.ic_sync_status)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setOngoing(true)
            .setContentIntent(PendingIntent.getActivity(
                this, 0, Intent(this, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP), flags
            ))
            .addAction(0, if (paused) "继续同步" else "暂停同步", action(if (paused) RESUME else PAUSE))
            .addAction(0, "关闭后台", action(STOP))
            .build()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == STOP || !enabled(this)) {
            starting = false
            prefs(this).edit().putBoolean("enabled", false).apply()
            stopSelf()
            return START_NOT_STICKY
        }
        if (!live) {
            starting = true
            try {
                val note = notification("正在连接已配对设备", false)
                if (Build.VERSION.SDK_INT >= 29) {
                    startForeground(NOTICE, note, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
                } else {
                    startForeground(NOTICE, note)
                }
                live = true
                getSystemService(ConnectivityManager::class.java)?.registerDefaultNetworkCallback(network)
            } catch (_: Exception) {
                starting = false
                prefs(this).edit().putBoolean("enabled", false).apply()
                warning = "系统未允许前台设备连接服务"
                stopSelf()
                return START_NOT_STICKY
            }
        }
        lifecycle.execute {
            if (!live || !enabled(this)) return@execute
            try {
                // START_STICKY can recreate this process without an Activity.
                // Re-open the same profile from disk, including relay and trust.
                val start = KeyboardBridge.start(this)
                val options = start.getJSONObject("config")
                val status = request(start)
                suspended = false
                writeText = options.optBoolean("background_text", false)
                updateMulticast(options.optBoolean("mdns", true))
                if (intent?.action == PAUSE || intent?.action == RESUME) {
                    request(command("pause").put("paused", intent.action == PAUSE))
                }
                if (!running && live) {
                    running = true
                    starting = false
                    monitor.execute { watch(status) }
                }
            } catch (_: Exception) {
                if (live && stopSelfResult(startId)) {
                    starting = false
                    prefs(this).edit().putBoolean("enabled", false).apply()
                    warning = "无法恢复后台连接，请打开应用检查设置"
                }
            }
        }
        return START_STICKY
    }

    @Synchronized
    private fun updateMulticast(enable: Boolean) {
        if (enable && live && multicast == null) {
            val wifi = applicationContext.getSystemService(WifiManager::class.java)
            multicast = runCatching {
                wifi?.createMulticastLock("Cliport:service")?.apply { acquire() }
            }.getOrNull()
            if (multicast == null) warning = "当前网络不支持后台组播，已配对设备仍可直连"
        } else if (!enable) {
            multicast?.let { if (it.isHeld) it.release() }
            multicast = null
        }
    }

    private fun watch(initial: JSONObject) {
        var status = initial
        var previous = initial.opt("revision") as? String
        while (live) {
            try {
                val paused = status.optBoolean("paused")
                val revision = status.opt("revision") as? String
                val peers = status.optJSONArray("trusted")
                val online = (0 until (peers?.length() ?: 0)).count {
                    peers?.optJSONObject(it)?.optBoolean("online") == true
                }
                val label = if (paused) "同步已暂停" else if (online == 0) "后台运行中，等待设备连接"
                    else "后台运行中，已连接 $online 台设备"
                if (label != lastNotice && live) {
                    getSystemService(NotificationManager::class.java)?.notify(NOTICE, notification(label, paused))
                    lastNotice = label
                }
                if (!paused && writeText && !resumed && revision != null && revision != previous &&
                    !revision.startsWith(status.getString("id") + "/")) {
                    applyReceivedText(revision)
                }
                previous = revision
                status = request(command("wait_for_change")
                    .put("revision", revision ?: JSONObject.NULL).put("paused", paused)
                    .put("online", online))
            } catch (_: Exception) {
                if (!live) return
                // A settings change can briefly stop the old engine. Only the
                // lifecycle owner may start its replacement.
                try { Thread.sleep(1000) } catch (_: InterruptedException) { return }
                status = runCatching { request(command("status")) }.getOrNull() ?: continue
            }
        }
    }

    private fun applyReceivedText(revision: String) {
        val clip = request(command("read"))
        val text = clip.opt("text") as? String ?: return
        if ("${clip.optString("origin")}/${clip.optLong("clock")}" != revision) return
        if (!live || resumed || !writeText || !enabled(this)) return
        val current = request(command("status"))
        if (current.optBoolean("paused") || current.optString("revision") != revision) return
        runCatching {
            val clipboard = requireNotNull(getSystemService(ClipboardManager::class.java))
            clipboard.setPrimaryClip(ClipData.newPlainText("Cliport", text))
            ClipboardImageProvider.clear()
            applied = revision
        }.onFailure { warning = "系统限制了后台写入，返回应用后重试" }
    }

    override fun onDestroy() {
        live = false
        starting = false
        running = false
        monitor.shutdownNow()
        runCatching { getSystemService(ConnectivityManager::class.java)?.unregisterNetworkCallback(network) }
        updateMulticast(false)
        stopForeground(STOP_FOREGROUND_REMOVE)
        releaseIfIdle(applicationContext)
        super.onDestroy()
    }
}
