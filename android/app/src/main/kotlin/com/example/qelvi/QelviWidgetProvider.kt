package com.solyomnorbert.qelvi

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.SystemClock
import android.util.Log
import android.view.View
import android.widget.RemoteViews
import android.widget.Toast
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** Standard Android app widget, also suitable for hosts which expose car widgets. */
class QelviWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(c: Context, manager: AppWidgetManager, ids: IntArray) {
        schedule(c)
    }

    override fun onAppWidgetOptionsChanged(c: Context, manager: AppWidgetManager, widgetId: Int, newOptions: Bundle) {
        schedule(c)
    }

    private fun schedule(c: Context) {
        val pending = goAsync()
        QelviRuntime.worker.post {
            try { refresh(c.applicationContext) } finally { pending.finish() }
        }
    }

    companion object {
        // This method is called only on the native worker (never on the UI thread).
        internal fun refresh(c: Context, overrideStatus: String? = null) {
            try {
                val manager = AppWidgetManager.getInstance(c)
                val ids = manager.getAppWidgetIds(ComponentName(c, QelviWidgetProvider::class.java))
                if (ids.isEmpty()) return
                val query = runCatching { QelviRuntime.journal(c).active() }
                val row = query.getOrNull()
                val running = row != null && QelviTrackingService.runningId() == row.id
                val canStart = row == null && query.isSuccess && QelviRuntime.canStart(c)
                val now = System.currentTimeMillis()
                val last = if (row == null) QelviRuntime.lastFinished(c) else null
                val status = overrideStatus ?: when {
                    query.isFailure -> "setup"
                    row != null && !running -> "interrupted"
                    row != null && (row.seen == null || now - row.seen > 15000 || !QelviRuntime.gpsEnabled(c)) -> "searching"
                    row != null -> "active"
                    !canStart -> "setup"
                    last != null -> "finished"
                    else -> "idle"
                }
                val views = RemoteViews(c.packageName, R.layout.qelvi_widget)
                val signalTime = if (status == "active") row?.seen else null
                val label = QelviRuntime.text(c, status) + (signalTime?.let {
                    " · " + SimpleDateFormat("HH:mm:ss", Locale.ROOT).format(Date(it))
                } ?: "")
                views.setTextViewText(R.id.status_text, label)
                views.setTextViewText(R.id.trip_distance, QelviRuntime.distance(c, row?.meters ?: last?.third ?: 0.0))
                val start = row?.start ?: last?.first ?: now
                val end = last?.second ?: now
                // The host chronometer ticks locally, without one broadcast per second.
                views.setViewVisibility(R.id.trip_timer, if (row != null) View.VISIBLE else View.GONE)
                views.setViewVisibility(R.id.trip_elapsed, if (row != null) View.GONE else View.VISIBLE)
                views.setChronometer(R.id.trip_timer, SystemClock.elapsedRealtime() - (now - start).coerceAtLeast(0L), null, row != null)
                views.setTextViewText(R.id.trip_elapsed, QelviRuntime.elapsed(start, end))
                views.setTextViewText(R.id.btn_start, "START")
                views.setTextViewText(R.id.btn_stop, "STOP")
                views.setViewVisibility(R.id.btn_start, if (canStart) View.VISIBLE else View.GONE)
                views.setViewVisibility(R.id.start_disabled, if (canStart) View.GONE else View.VISIBLE)
                views.setViewVisibility(R.id.btn_stop, if (row != null) View.VISIBLE else View.GONE)
                views.setViewVisibility(R.id.stop_disabled, if (row != null) View.GONE else View.VISIBLE)
                // Explicit immutable PendingIntents; stale STOP carries the displayed ID.
                views.setOnClickPendingIntent(R.id.btn_start, if (canStart) QelviWidgetActionReceiver.startIntent(c) else null)
                views.setOnClickPendingIntent(R.id.btn_stop, row?.let { QelviWidgetActionReceiver.stopIntent(c, it.id) })
                manager.updateAppWidget(ids, views)
            } catch (e: Exception) { Log.w("Qelvi", "Widget refresh failed", e) }
        }
    }
}

class QelviWidgetActionReceiver : BroadcastReceiver() {
    companion object {
        private const val START = "qelvi.widget.START"
        private const val STOP = "qelvi.widget.STOP"
        private fun pending(c: Context, action: String, id: String? = null): PendingIntent {
            val intent = Intent(c, QelviWidgetActionReceiver::class.java).setAction(action)
                .setData(Uri.Builder().scheme("qelvi").authority("widget").appendPath(action)
                    .appendPath(id ?: "new").build())
                .putExtra(QelviTrackingService.ID, id)
            return PendingIntent.getBroadcast(c, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        }
        internal fun startIntent(c: Context) = pending(c, START)
        internal fun stopIntent(c: Context, id: String) = pending(c, STOP, id)
    }

    override fun onReceive(c: Context, intent: Intent) {
        val app = c.applicationContext
        when (intent.action) {
            START -> {
                // Start synchronously inside the user's widget interaction, not from a timer.
                try {
                    check(QelviRuntime.canStart(app)) { "Check location and trip settings in Qelvi" }
                    QelviTrackingService.launch(app, QelviTrackingService.START)
                } catch (e: Exception) {
                    Log.w("Qelvi", "Widget start denied", e)
                    Toast.makeText(app, QelviRuntime.text(app, "failed"), Toast.LENGTH_SHORT).show()
                    val pending = goAsync()
                    QelviRuntime.worker.post {
                        try { QelviWidgetProvider.refresh(app, "failed") } finally { pending.finish() }
                    }
                }
            }
            STOP -> {
                val id = intent.getStringExtra(QelviTrackingService.ID) ?: return
                val pending = goAsync()
                QelviRuntime.worker.post {
                    try {
                        QelviRuntime.finish(app, id)
                    } catch (e: Exception) {
                        Log.w("Qelvi", "Widget stop failed", e)
                        QelviWidgetProvider.refresh(app)
                    } finally { pending.finish() }
                }
            }
        }
    }
}
