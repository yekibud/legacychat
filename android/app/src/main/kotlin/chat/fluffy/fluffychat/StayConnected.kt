package chat.fluffy.fluffychat

// LJ fork: "Stay connected". Keeps the app running without a screen, so its own
// connection to the Matrix server can bring new messages without Google push or
// a UnifiedPush app. The waiting itself is in lib/utils/notifications/stay_connected.dart.

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import androidx.core.app.NotificationCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/** The one notification that the always-on services share: Android keeps it
 *  until the last service that uses its ID has stopped. */
object AlwaysOnNotification {
    private const val ID = 41
    private const val CHANNEL = "phonesms"
    // Running, not just switched on: Android can stop a service by itself.
    private val running = mutableSetOf<Service>()

    fun show(service: Service) {
        running.add(service)
        val n = build(service)
        if (Build.VERSION.SDK_INT >= 34) {
            service.startForeground(ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_REMOTE_MESSAGING)
        } else {
            service.startForeground(ID, n)
        }
    }

    /** The text has to change if another service goes on without this one. */
    fun stopped(service: Service) {
        running.remove(service)
        running.firstOrNull()?.let {
            it.getSystemService(NotificationManager::class.java).notify(ID, build(it))
        }
    }

    private fun build(context: Context): Notification {
        val texts = running.any { it is PhoneSmsService }
        val connected = running.any { it is StayConnectedService }
        context.getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL, "Running in the background", NotificationManager.IMPORTANCE_MIN))
        val open = PendingIntent.getActivity(context, 0,
            context.packageManager.getLaunchIntentForPackage(context.packageName), PendingIntent.FLAG_IMMUTABLE)
        return NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.notifications_icon)
            .setContentTitle(when {
                texts && connected -> "Connected, and syncing texts"
                connected -> "Connected for new messages"
                else -> "Texts sync to LegacyChat"
            })
            .setContentText(
                if (connected) "LegacyChat gets your messages without Google push"
                else "Your texts show up in LegacyChat on all your devices")
            .setOngoing(true)
            .setContentIntent(open)
            .build()
    }
}

object StayConnected {
    private const val CHANNEL = "io.github.ljlongwing.legacychat/stay_connected"
    private const val PREFS = "stay_connected"
    private var channel: MethodChannel? = null
    private var wakeLock: PowerManager.WakeLock? = null

    fun register(context: Context, engine: FlutterEngine) {
        val app = context.applicationContext
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).apply {
            setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "start" -> {
                            setEnabled(app, true)
                            start(app)
                            result.success(null)
                        }
                        "stop" -> {
                            setEnabled(app, false)
                            app.stopService(Intent(app, StayConnectedService::class.java))
                            result.success(null)
                        }
                        "askBatteryExemption" -> {
                            askBatteryExemption(app)
                            result.success(null)
                        }
                        // The phone may go back to sleep right after an answer
                        // comes in, before the app has dealt with it.
                        "awake" -> {
                            if (call.arguments == true) awake(app) else wakeLock?.takeIf { it.isHeld }?.release()
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("stay_connected", e.message, null)
                }
            }
        }
    }

    fun isEnabled(c: Context) = c.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean("enabled", false)

    private fun setEnabled(c: Context, on: Boolean) =
        c.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean("enabled", on).apply()

    fun start(c: Context) {
        val i = Intent(c, StayConnectedService::class.java)
        if (Build.VERSION.SDK_INT >= 26) c.startForegroundService(i) else c.startService(i)
    }

    /** Tells the Dart side to look at its connection; on the main thread. */
    fun tell(c: Context, event: String) {
        awake(c)
        channel?.invokeMethod(event, null)
    }

    private fun awake(c: Context) {
        val lock = wakeLock ?: c.getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "legacychat:stay_connected")
            .apply { setReferenceCounted(false) }.also { wakeLock = it }
        lock.acquire(30_000)
    }
}

class StayConnectedBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (!StayConnected.isEnabled(context)) return
        try {
            StayConnected.start(context)
        } catch (e: Exception) {
            // Android may refuse a background start; the app restarts it when opened.
            android.util.Log.w("StayConnected", "start after boot/update failed", e)
        }
    }
}

class StayConnectedService : Service() {
    private val main = Handler(Looper.getMainLooper())
    private var network: Network? = null
    private var hadNetwork = false
    private val networkCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(now: Network) {
            val changed = hadNetwork && network != now
            hadNetwork = true
            network = now
            if (changed) main.post { StayConnected.tell(this@StayConnectedService, "networkChanged") }
        }

        override fun onLost(lost: Network) {
            // Same network back later: still a new connection.
            if (network == lost) network = null
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        AlwaysOnNotification.show(this)
        // Started without a screen, after a reboot for one: this runs main().
        MainActivity.provideRunningEngine(applicationContext)
        getSystemService(ConnectivityManager::class.java).registerDefaultNetworkCallback(networkCallback)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        AlwaysOnNotification.show(this)
        if (intent?.action == CHECK) StayConnected.tell(this, "check")
        scheduleCheck()
        return START_STICKY
    }

    override fun onDestroy() {
        getSystemService(AlarmManager::class.java).cancel(checkIntent())
        getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(networkCallback)
        super.onDestroy()
        AlwaysOnNotification.stopped(this)
    }

    /** Timers in the app stand still while the phone sleeps, so a connection
     *  that died without a word is only noticed with an alarm. */
    private fun scheduleCheck() {
        getSystemService(AlarmManager::class.java).setAndAllowWhileIdle(
            AlarmManager.ELAPSED_REALTIME_WAKEUP, SystemClock.elapsedRealtime() + CHECK_EVERY, checkIntent())
    }

    private fun checkIntent() = PendingIntent.getForegroundService(
        this, 0, Intent(this, StayConnectedService::class.java).setAction(CHECK), PendingIntent.FLAG_IMMUTABLE)

    private companion object {
        const val CHECK = "io.github.ljlongwing.legacychat.CHECK_CONNECTION"
        const val CHECK_EVERY = 15 * 60_000L
    }
}
