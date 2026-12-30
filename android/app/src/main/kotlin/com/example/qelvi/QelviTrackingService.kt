package com.solyomnorbert.qelvi

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log

/** One user-initiated location foreground service shared by phone and widgets. */
class QelviTrackingService : Service(), LocationListener {
    companion object {
        internal const val START = "qelvi.trip.START"
        internal const val RESUME = "qelvi.trip.RESUME"
        internal const val ID = "trip_id"
        private const val CHANNEL = "qelvi_native_tracking"
        private const val NOTIFICATION_ID = 5140
        @Volatile private var instance: QelviTrackingService? = null

        internal fun runningId(): String? = instance?.tripId

        internal fun launch(c: Context, action: String, id: String? = null) {
            val intent = Intent(c, QelviTrackingService::class.java).setAction(action).putExtra(ID, id)
            if (Build.VERSION.SDK_INT >= 26) c.startForegroundService(intent) else c.startService(intent)
        }

        // Must run on QelviRuntime.worker, after the database commit.
        internal fun stopMatching(id: String) {
            val s = instance ?: return
            if (s.tripId == id) s.stopRecording()
        }
    }

    @Volatile private var tripId: String? = null
    @Volatile private var destroyed = false
    private var startCommandId = 0
    private var listening = false
    private var wakeLease: PowerManager.WakeLock? = null
    private var wakeRenewedAt = 0L
    private lateinit var manager: LocationManager
    private lateinit var notifications: NotificationManager

    override fun onCreate() {
        super.onCreate()
        instance = this
        manager = getSystemService(Context.LOCATION_SERVICE) as LocationManager
        notifications = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26) {
            notifications.createNotificationChannel(NotificationChannel(CHANNEL, "Qelvi GPS", NotificationManager.IMPORTANCE_LOW))
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Android requires prompt foreground promotion, before any SQLite work.
        try {
            if (tripId == null) {
                val n = notification(null)
                if (Build.VERSION.SDK_INT >= 29) startForeground(NOTIFICATION_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
                else startForeground(NOTIFICATION_ID, n)
            }
        } catch (e: Exception) {
            Log.w("Qelvi", "Foreground start denied", e)
            stopSelfResult(startId)
            QelviRuntime.worker.post { QelviWidgetProvider.refresh(applicationContext, "failed") }
            return START_NOT_STICKY
        }
        val action = intent?.action
        val expected = intent?.getStringExtra(ID)
        QelviRuntime.worker.post {
            if (destroyed) return@post
            startCommandId = startId
            try {
                val journal = QelviRuntime.journal(this)
                val existing = journal.active()
                if (tripId != null && existing != null && existing.id == tripId) {
                    publish(existing)
                    return@post
                }
                if (listening) unsubscribe()
                check(QelviRuntime.fine(this) && QelviRuntime.gpsEnabled(this)) { "Precise GPS is required" }
                // A sticky restart and widget START are background operations.
                if (action != RESUME) check(QelviRuntime.background(this)) { "Background location permission required" }
                val meta = if (action == START) {
                    check(existing == null) { "Trip already active" }
                    QelviRuntime.metadata(this)
                } else null
                if (action != START) {
                    check(existing != null && (action == null || existing.id == expected)) { "No matching active trip" }
                }
                // Register first, so a failed permission/provider check does not create an empty widget trip.
                @Suppress("MissingPermission")
                manager.requestLocationUpdates(LocationManager.GPS_PROVIDER, 1000L, 0f, this, QelviRuntime.worker.looper)
                listening = true
                val row = if (meta != null) journal.begin(meta) else checkNotNull(existing)
                tripId = row.id
                renewWakeLease()
                publish(row)
                QelviRuntime.worker.removeCallbacks(pulse)
                QelviRuntime.worker.postDelayed(pulse, 5000)
            } catch (e: Exception) {
                Log.w("Qelvi", "Tracking start failed", e)
                stopRecording()
                QelviWidgetProvider.refresh(applicationContext, "failed")
            }
        }
        // Only a previously started ongoing trip can be resumed on process recreation.
        return START_STICKY
    }

    private val pulse = object : Runnable {
        override fun run() {
            if (destroyed || tripId == null) return
            try {
                val row = QelviRuntime.journal(this@QelviTrackingService).active()
                if (row == null || row.id != tripId || !QelviRuntime.fine(this@QelviTrackingService)) {
                    stopRecording()
                    QelviWidgetProvider.refresh(applicationContext)
                    return
                }
                renewWakeLease()
                publish(row)
            } catch (e: Exception) { Log.w("Qelvi", "Tracking refresh failed", e) }
            if (!destroyed && tripId != null) QelviRuntime.worker.postDelayed(this, 5000)
        }
    }

    override fun onLocationChanged(location: Location) {
        val id = tripId ?: return
        if (destroyed) return
        try {
            val row = QelviRuntime.journal(this).record(id, location)
            if (row == null || row.id != id || row.end != null) {
                stopRecording()
                QelviWidgetProvider.refresh(applicationContext)
            }
        } catch (e: Exception) { Log.w("Qelvi", "GPS journal write failed", e) }
    }
    override fun onProviderEnabled(provider: String) {}
    override fun onProviderDisabled(provider: String) { /* pulse reports waiting for GPS */ }
    @Deprecated("Legacy LocationListener callback")
    override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}

    private fun publish(row: QelviJournal.Trip) {
        notifications.notify(NOTIFICATION_ID, notification(row))
        QelviWidgetProvider.refresh(applicationContext)
    }

    private fun notification(row: QelviJournal.Trip?): Notification {
        val now = System.currentTimeMillis()
        val open = PendingIntent.getActivity(this, 5140, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val n = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL) else Notification.Builder(this)
        n.setSmallIcon(R.drawable.qelvi_tracking_status)
            .setContentTitle("Qelvi · " + QelviRuntime.text(this, if (row == null) "starting"
                else if (row.seen == null || now - row.seen > 15000 || !QelviRuntime.gpsEnabled(this)) "searching" else "active"))
            .setContentText(if (row == null) "GPS" else QelviRuntime.distance(this, row.meters))
            .setContentIntent(open).setOngoing(true).setOnlyAlertOnce(true).setShowWhen(row != null)
            .setVisibility(Notification.VISIBILITY_PUBLIC).setCategory(Notification.CATEGORY_SERVICE)
        if (row != null) {
            n.setWhen(row.start).setUsesChronometer(true)
            n.addAction(Notification.Action.Builder(android.R.drawable.ic_media_pause, "STOP",
                QelviWidgetActionReceiver.stopIntent(this, row.id)).build())
        }
        return n.build()
    }

    // Bound the partial wake lock to active recording; renew a finite lease
    // while the service is alive rather than holding an unbounded lock.
    private fun renewWakeLease() {
        val now = SystemClock.elapsedRealtime()
        if (wakeLease?.isHeld == true && now - wakeRenewedAt < 300000L) return
        runCatching {
            val lease = wakeLease ?: (getSystemService(Context.POWER_SERVICE) as PowerManager)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Qelvi:ActiveTrip").apply { setReferenceCounted(false) }
            wakeLease = lease
            lease.acquire(600000L)
            wakeRenewedAt = now
        }.onFailure { Log.w("Qelvi", "Wake lease unavailable", it) }
    }

    private fun releaseWakeLease() {
        runCatching { wakeLease?.let { if (it.isHeld) it.release() } }
        wakeLease = null
    }

    private fun unsubscribe() {
        if (listening) runCatching { manager.removeUpdates(this) }
        listening = false
        releaseWakeLease()
    }

    private fun stopRecording() {
        tripId = null
        unsubscribe()
        QelviRuntime.worker.removeCallbacks(pulse)
        // Do not stop a newer service command queued by another START.
        stopSelfResult(startCommandId)
    }

    override fun onDestroy() {
        destroyed = true
        if (instance === this) instance = null
        QelviRuntime.worker.post {
            unsubscribe()
            tripId = null
            QelviRuntime.worker.removeCallbacks(pulse)
            // OS termination is NOT a user STOP. Leave the journal resumable.
            QelviWidgetProvider.refresh(applicationContext)
        }
        super.onDestroy()
    }
}
