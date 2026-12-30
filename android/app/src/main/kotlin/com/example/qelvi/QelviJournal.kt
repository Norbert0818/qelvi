package com.solyomnorbert.qelvi

import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.location.Location
import java.io.File
import java.util.UUID
import kotlin.math.*

/** Opens the existing sqflite journal. Never creates a second database. */
internal class QelviJournal(private val path: String) {
    data class Trip(
        val id: String, val start: Long, val end: Long?, val meters: Double,
        val firstLat: Double?, val lastLat: Double?, val lastLon: Double?,
        val lastAcc: Double?, val lastTime: Long?, val seen: Long?, val gaps: Int
    )

    private fun <T> db(block: (SQLiteDatabase) -> T): T {
        require(File(path).isFile) { "Open Qelvi on the phone first" }
        return SQLiteDatabase.openDatabase(path, null, SQLiteDatabase.OPEN_READWRITE).use(block)
    }

    private fun <T> transaction(db: SQLiteDatabase, block: () -> T): T {
        db.beginTransactionNonExclusive()
        try {
            val value = block()
            db.setTransactionSuccessful()
            return value
        } finally { db.endTransaction() }
    }

    private fun row(db: SQLiteDatabase, where: String, args: Array<String> = emptyArray()): Trip? =
        db.rawQuery("SELECT id,start_ms,end_ms,meters,first_lat,last_lat,last_lon,last_acc,last_ms,seen_ms,gaps FROM trips WHERE $where LIMIT 1", args).use { c ->
            if (!c.moveToFirst()) null else Trip(c.getString(0), c.getLong(1), c.longOrNull(2), c.getDouble(3),
                c.doubleOrNull(4), c.doubleOrNull(5), c.doubleOrNull(6), c.doubleOrNull(7),
                c.longOrNull(8), c.longOrNull(9), c.getInt(10))
        }

    private fun Cursor.longOrNull(i: Int) = if (isNull(i)) null else getLong(i)
    private fun Cursor.doubleOrNull(i: Int) = if (isNull(i)) null else getDouble(i)
    fun active(): Trip? = db { row(it, "end_ms IS NULL") }

    fun begin(metadata: String, now: Long = System.currentTimeMillis()): Trip = db { d ->
        transaction(d) {
            check(row(d, "end_ms IS NULL") == null) { "Trip already active" }
            val id = UUID.randomUUID().toString()
            d.execSQL("INSERT INTO trips(id,start_ms,metadata) VALUES(?,?,?)", arrayOf(id, now, metadata))
            checkNotNull(row(d, "id=?", arrayOf(id)))
        }
    }

    fun record(id: String, location: Location): Trip? {
        val accuracy = location.accuracy.toDouble()
        val lat = location.latitude
        val lon = location.longitude
        val time = location.time
        val now = System.currentTimeMillis()
        if (!location.hasAccuracy() || !accuracy.isFinite() || accuracy <= 0 || accuracy > 50 ||
            !lat.isFinite() || !lon.isFinite() || abs(lat) > 90 || abs(lon) > 180 ||
            now - time > 30000 || time - now > 5000) return active()
        return db { d ->
            transaction(d) {
                val r = row(d, "id=? AND end_ms IS NULL", arrayOf(id)) ?: return@transaction null
                if (time < r.start || time <= (r.seen ?: 0L)) return@transaction r
                var meters = r.meters
                var gaps = r.gaps
                if (r.lastLat != null && r.lastLon != null && r.lastTime != null) {
                    val distances = FloatArray(1)
                    Location.distanceBetween(r.lastLat, r.lastLon, lat, lon, distances)
                    val step = distances[0].toDouble()
                    if (r.seen != null && time - r.seen > 60000) {
                        gaps++
                    } else {
                        val threshold = max(4.0, min(20.0, (accuracy + (r.lastAcc ?: accuracy)) * 0.45))
                        val stationary = location.hasSpeed() && location.speed >= 0 && location.speed < 0.7f
                        if (step < threshold || (stationary && step < accuracy + (r.lastAcc ?: accuracy))) {
                            d.execSQL("UPDATE trips SET seen_ms=? WHERE id=?", arrayOf(time, id))
                            return@transaction row(d, "id=?", arrayOf(id))
                        }
                        val seconds = (time - r.lastTime) / 1000.0
                        if (seconds <= 0 || step / seconds > 55) return@transaction r
                        meters += step
                    }
                }
                if (r.firstLat == null && time - r.start > 60000) gaps++
                d.execSQL("UPDATE trips SET first_lat=COALESCE(first_lat,?),first_lon=COALESCE(first_lon,?),first_acc=COALESCE(first_acc,?),meters=?,last_lat=?,last_lon=?,last_acc=?,last_ms=?,seen_ms=?,gaps=? WHERE id=?",
                    arrayOf(lat, lon, accuracy, meters, lat, lon, accuracy, time, time, gaps, id))
                d.execSQL("INSERT INTO points(trip_id,time_ms,lat,lon,accuracy) VALUES(?,?,?,?,?)",
                    arrayOf(id, time, lat, lon, accuracy))
                row(d, "id=?", arrayOf(id))
            }
        }
    }

    /** Id-specific and idempotent. A stale STOP never finishes another trip. */
    fun finish(id: String, now: Long = System.currentTimeMillis()): Trip? = db { d ->
        transaction(d) {
            val r = row(d, "id=?", arrayOf(id)) ?: return@transaction null
            if (r.end != null) return@transaction r
            val end = max(now, r.start)
            val gaps = r.gaps + if (r.seen == null || end - r.seen > 60000) 1 else 0
            d.execSQL("UPDATE trips SET end_ms=?,gaps=? WHERE id=? AND end_ms IS NULL", arrayOf(end, gaps, id))
            row(d, "id=?", arrayOf(id))
        }
    }
}
