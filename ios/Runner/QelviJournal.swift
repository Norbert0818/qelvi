import Foundation
import CoreLocation
import SQLite3

// Uses the v1.3 SQLite schema as-is. The single active trip is checked inside
// BEGIN IMMEDIATE so a widget and the Flutter UI cannot start two trips.
enum QelviNativeError: LocalizedError {
    case unavailable, noSettings, permission, alreadyActive, noActive, staleTrip, database(String)
    var errorDescription: String? {
        switch self {
        case .unavailable: return "Open Qelvi on your phone first."
        case .noSettings: return "Set the vehicle, driver and event in Qelvi first."
        case .permission: return "Enable location access in Qelvi. Starting from the car requires Always location access."
        case .alreadyActive: return "A trip is already active."
        case .noActive: return "No active trip."
        case .staleTrip: return "The displayed trip is no longer active."
        case .database(let message): return "Qelvi database: \(message)"
        }
    }
}

struct QelviTripRecord {
    let id: String
    let startMS: Int64
    let endMS: Int64?
    let meters: Double
    let firstLat: Double?
    let lastLat: Double?
    let lastLon: Double?
    let lastAcc: Double?
    let lastMS: Int64?
    let seenMS: Int64?
    let gaps: Int64

    var startDate: Date { Date(timeIntervalSince1970: Double(startMS) / 1000) }
    var endDate: Date? { endMS.map { Date(timeIntervalSince1970: Double($0) / 1000) } }
}

final class QelviJournal {
    private let path: String
    init(path: String) { self.path = path }
    static func milliseconds(_ date: Date = Date()) -> Int64 { Int64(date.timeIntervalSince1970 * 1000) }

    private enum Value { case text(String), int(Int64), real(Double) }
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private let select = "SELECT id,start_ms,end_ms,meters,first_lat,last_lat,last_lon,last_acc,last_ms,seen_ms,gaps FROM trips"

    private func withDB<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
        var p: OpaquePointer?
        let code = sqlite3_open_v2(path, &p, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil)
        guard code == SQLITE_OK, let db = p else {
            if let p { sqlite3_close(p) }
            throw QelviNativeError.unavailable
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2000)
        return try body(db)
    }

    private func error(_ db: OpaquePointer) -> QelviNativeError {
        .database(String(cString: sqlite3_errmsg(db)))
    }

    private func statement<T>(_ db: OpaquePointer, _ sql: String, _ values: [Value],
                              _ body: (OpaquePointer) throws -> T) throws -> T {
        var p: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &p, nil) == SQLITE_OK, let stmt = p else { throw error(db) }
        defer { sqlite3_finalize(stmt) }
        for (index, value) in values.enumerated() {
            let i = Int32(index + 1)
            let code: Int32
            switch value {
            case .text(let s): code = sqlite3_bind_text(stmt, i, s, -1, Self.transient)
            case .int(let n): code = sqlite3_bind_int64(stmt, i, n)
            case .real(let n): code = sqlite3_bind_double(stmt, i, n)
            }
            guard code == SQLITE_OK else { throw error(db) }
        }
        return try body(stmt)
    }

    private func execute(_ db: OpaquePointer, _ sql: String, _ values: [Value] = []) throws {
        try statement(db, sql, values) { stmt in
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw error(db) }
        }
    }

    private func transaction<T>(_ db: OpaquePointer, _ body: () throws -> T) throws -> T {
        try execute(db, "BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute(db, "COMMIT")
            return result
        } catch {
            try? execute(db, "ROLLBACK")
            throw error
        }
    }

    private func row(_ db: OpaquePointer, where clause: String, values: [Value] = []) throws -> QelviTripRecord? {
        try statement(db, select + " " + clause + " LIMIT 1", values) { s in
            let result = sqlite3_step(s)
            if result == SQLITE_DONE { return nil }
            guard result == SQLITE_ROW, let id = sqlite3_column_text(s, 0) else { throw error(db) }
            func integer(_ index: Int32) -> Int64? {
                sqlite3_column_type(s, index) == SQLITE_NULL ? nil : sqlite3_column_int64(s, index)
            }
            func real(_ index: Int32) -> Double? {
                sqlite3_column_type(s, index) == SQLITE_NULL ? nil : sqlite3_column_double(s, index)
            }
            return QelviTripRecord(id: String(cString: id), startMS: sqlite3_column_int64(s, 1),
                endMS: integer(2), meters: sqlite3_column_double(s, 3), firstLat: real(4),
                lastLat: real(5), lastLon: real(6), lastAcc: real(7), lastMS: integer(8),
                seenMS: integer(9), gaps: sqlite3_column_int64(s, 10))
        }
    }

    func active() throws -> QelviTripRecord? { try withDB { try row($0, where: "WHERE end_ms IS NULL") } }

    func begin(metadata: String, at date: Date = Date()) throws -> QelviTripRecord {
        try withDB { db in
            try transaction(db) {
                guard try row(db, where: "WHERE end_ms IS NULL") == nil else { throw QelviNativeError.alreadyActive }
                let id = UUID().uuidString
                try execute(db, "INSERT INTO trips(id,start_ms,metadata) VALUES(?,?,?)", [.text(id), .int(Self.milliseconds(date)), .text(metadata)])
                guard let r = try row(db, where: "WHERE id = ?", values: [.text(id)]) else { throw QelviNativeError.unavailable }
                return r
            }
        }
    }

    // Same acceptance rules as TrackingStore.record in Dart. Keep raw accepted points
    // until the original Flutter import has successfully saved the day sheet.
    func record(id: String, location: CLLocation) throws -> QelviTripRecord? {
        let acc = location.horizontalAccuracy, lat = location.coordinate.latitude, lon = location.coordinate.longitude
        let t = Self.milliseconds(location.timestamp), now = Self.milliseconds()
        guard acc.isFinite, acc > 0, acc <= 50, lat.isFinite, lon.isFinite,
              abs(lat) <= 90, abs(lon) <= 180, now - t <= 30000, t - now <= 5000 else { return try active() }
        return try withDB { db in
            try transaction(db) {
                guard let r = try row(db, where: "WHERE id = ? AND end_ms IS NULL", values: [.text(id)]) else { return nil }
                guard t >= r.startMS, t > (r.seenMS ?? 0) else { return r }
                var meters = r.meters, gaps = r.gaps
                if let pLat = r.lastLat, let pLon = r.lastLon, let last = r.lastMS {
                    let step = CLLocation(latitude: pLat, longitude: pLon).distance(from: location)
                    let gap = r.seenMS.map { t - $0 > 60000 } ?? false
                    if gap { gaps += 1 }
                    else {
                        let threshold = max(4.0, min(20.0, (acc + (r.lastAcc ?? acc)) * 0.45))
                        let stationary = location.speed >= 0 && location.speed < 0.7
                        if step < threshold || (stationary && step < acc + (r.lastAcc ?? acc)) {
                            try execute(db, "UPDATE trips SET seen_ms=? WHERE id=?", [.int(t), .text(id)])
                            return try row(db, where: "WHERE id=?", values: [.text(id)])
                        }
                        let seconds = Double(t - last) / 1000.0
                        guard seconds > 0, step / seconds <= 55 else { return r }
                        meters += step
                    }
                }
                if r.firstLat == nil && t - r.startMS > 60000 { gaps += 1 }
                try execute(db, """
                    UPDATE trips SET first_lat=COALESCE(first_lat,?),first_lon=COALESCE(first_lon,?),
                    first_acc=COALESCE(first_acc,?),meters=?,last_lat=?,last_lon=?,last_acc=?,last_ms=?,seen_ms=?,gaps=? WHERE id=?
                    """, [.real(lat), .real(lon), .real(acc), .real(meters), .real(lat), .real(lon), .real(acc), .int(t), .int(t), .int(gaps), .text(id)])
                try execute(db, "INSERT INTO points(trip_id,time_ms,lat,lon,accuracy) VALUES(?,?,?,?,?)",
                    [.text(id), .int(t), .real(lat), .real(lon), .real(acc)])
                return try row(db, where: "WHERE id=?", values: [.text(id)])
            }
        }
    }

    func finish(expectedID: String, at date: Date = Date()) throws -> QelviTripRecord {
        try withDB { db in
            try transaction(db) {
                guard let r = try row(db, where: "WHERE id = ?", values: [.text(expectedID)]) else { throw QelviNativeError.staleTrip }
                if r.endMS != nil { return r }
                let end = max(Self.milliseconds(date), r.startMS)
                let gap = r.seenMS.map { end - $0 > 60000 } ?? true
                try execute(db, "UPDATE trips SET end_ms=?,gaps=? WHERE id=? AND end_ms IS NULL", [.int(end), .int(r.gaps + (gap ? 1 : 0)), .text(expectedID)])
                guard let finished = try row(db, where: "WHERE id=?", values: [.text(expectedID)]) else { throw QelviNativeError.unavailable }
                return finished
            }
        }
    }
}
