package com.solyomnorbert.qelvi

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.location.LocationManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import org.json.JSONObject
import java.io.File
import java.util.Locale

/** All native journal commands and GPS writes are serialized on this worker. */
internal object QelviRuntime {
    private val thread = HandlerThread("QelviJournal").apply { start() }
    val worker = Handler(thread.looper)
    val main = Handler(Looper.getMainLooper())
    private fun prefs(c: Context) = c.getSharedPreferences("qelvi_native_tracking", Context.MODE_PRIVATE)

    fun configure(c: Context, path: String, metadata: String, language: String) {
        require(File(path).isFile && File(path).canonicalFile == c.getDatabasePath("qelvi_tracking.db").canonicalFile) {
            "Unexpected tracking journal path"
        }
        JSONObject(metadata) // Validate before persisting.
        check(prefs(c).edit().putString("path", path).putString("metadata", metadata)
            .putString("language", language).commit())
    }

    fun journal(c: Context): QelviJournal {
        val path = prefs(c).getString("path", null) ?: c.getDatabasePath("qelvi_tracking.db").absolutePath
        return QelviJournal(path)
    }

    fun metadata(c: Context): String {
        val value = prefs(c).getString("metadata", null) ?: error("Open Qelvi on the phone first")
        val json = JSONObject(value)
        check(listOf("carNumber", "driverName", "eventName").all { json.optString(it).isNotBlank() }) {
            "Set vehicle, driver and event in Qelvi"
        }
        return value
    }

    fun fine(c: Context) = c.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
    fun background(c: Context) = fine(c) && (Build.VERSION.SDK_INT < 29 ||
        c.checkSelfPermission(Manifest.permission.ACCESS_BACKGROUND_LOCATION) == PackageManager.PERMISSION_GRANTED)
    fun gpsEnabled(c: Context): Boolean = runCatching {
        (c.getSystemService(Context.LOCATION_SERVICE) as LocationManager).isProviderEnabled(LocationManager.GPS_PROVIDER)
    }.getOrDefault(false)
    fun canStart(c: Context) = background(c) && gpsEnabled(c) &&
        runCatching { metadata(c); c.getDatabasePath("qelvi_tracking.db").isFile }.getOrDefault(false)

    fun lang(c: Context) = prefs(c).getString("language", "en") ?: "en"
    fun text(c: Context, key: String): String {
        val idx = when (lang(c)) { "hu" -> 1; "ro" -> 2; else -> 0 }
        return when (key) {
            "idle" -> listOf("Ready", "Indulásra kész", "Pregătit")
            "active" -> listOf("Recording", "Mérés aktív", "Înregistrare")
            "searching" -> listOf("Waiting for GPS", "GPS keresése", "Caută GPS")
            "interrupted" -> listOf("Check GPS", "GPS ellenőrzése", "Verifică GPS")
            "finished" -> listOf("Trip saved", "Út mentve", "Traseu salvat")
            "setup" -> listOf("Set up in Qelvi", "Beállítás a Qelviben", "Configurează Qelvi")
            "starting" -> listOf("Starting", "Indítás", "Pornire")
            "failed" -> listOf("Open Qelvi to check", "Ellenőrizd a Qelviben", "Verifică în Qelvi")
            else -> listOf(key, key, key)
        }[idx]
    }

    fun distance(c: Context, meters: Double) = String.format(Locale.forLanguageTag(lang(c)), "%.2f km", meters / 1000.0)
    fun elapsed(start: Long, end: Long): String {
        val s = ((end - start).coerceAtLeast(0L)) / 1000
        return String.format(Locale.ROOT, "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }

    fun saveFinished(c: Context, r: QelviJournal.Trip) {
        if (r.end == null) return
        prefs(c).edit().putLong("last_start", r.start).putLong("last_end", r.end)
            .putString("last_meters", r.meters.toString()).commit()
    }
    fun lastFinished(c: Context): Triple<Long, Long, Double>? {
        val p = prefs(c)
        val end = p.getLong("last_end", 0)
        if (end == 0L) return null
        return Triple(p.getLong("last_start", end), end, p.getString("last_meters", null)?.toDoubleOrNull() ?: 0.0)
    }

    /** Stop only the displayed trip, even if the old service was killed. */
    fun finish(c: Context, id: String): QelviJournal.Trip {
        val journal = journal(c)
        val active = journal.active()
        check(active == null || active.id == id) { "Displayed trip is no longer active" }
        val finished = checkNotNull(journal.finish(id))
        if (active != null) saveFinished(c, finished)
        QelviTrackingService.stopMatching(id)
        QelviWidgetProvider.refresh(c)
        return finished
    }
}
