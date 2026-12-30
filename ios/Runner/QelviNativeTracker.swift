import Foundation
import UIKit
import CoreLocation

/// The iOS app and LiveActivityIntents share this service. Flutter still owns
/// day-sheet import, archive and export. No new DB or server is created.
@MainActor
final class QelviNativeTracker: NSObject, CLLocationManagerDelegate {
    static let shared = QelviNativeTracker()
    private let defaults = UserDefaults.standard
    private let writer = QelviActivityPublisher()
    private lazy var manager: CLLocationManager = {
        let m = CLLocationManager()
        m.delegate = self
        m.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        m.activityType = .automotiveNavigation
        m.distanceFilter = kCLDistanceFilterNone
        m.pausesLocationUpdatesAutomatically = false
        m.allowsBackgroundLocationUpdates = true
        m.showsBackgroundLocationIndicator = true
        return m
    }()
    private var currentID: String?
    private var managerStarted = false
    private var lastState = QelviSharedState.load()
    private var widgetRefreshAt = Date.distantPast
    private var lastSignalState = ""
    private let pathKey = "qelvi.native.journalPath.v1"
    private let metadataKey = "qelvi.native.tripMetadata.v1"
    private let languageKey = "qelvi.native.language.v1"

    var language: String { defaults.string(forKey: languageKey) ?? "en" }

    private func journal() throws -> QelviJournal {
        let stored = defaults.string(forKey: pathKey)
        // The sqflite iOS database lives in Documents. Resolve again if an update
        // changes the sandbox's absolute path. Never silently create another DB.
        let fallback = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("qelvi_tracking.db").path
        let candidates = [stored, fallback].compactMap { $0 }
        guard let path = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            throw QelviNativeError.unavailable
        }
        return QelviJournal(path: path)
    }

    private func readyMetadata() throws -> String {
        guard let raw = defaults.string(forKey: metadataKey), let data = raw.data(using: .utf8),
              let meta = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw QelviNativeError.noSettings }
        for key in ["carNumber", "driverName", "eventName"] {
            guard let value = meta[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw QelviNativeError.noSettings }
        }
        return raw
    }

    private func permitted(inBackground: Bool) -> Bool {
        guard CLLocationManager.locationServicesEnabled() else { return false }
        let status = manager.authorizationStatus
        return status == .authorizedAlways || (!inBackground && status == .authorizedWhenInUse)
    }

    var hasCarPermission: Bool { manager.authorizationStatus == .authorizedAlways }
    func requestCarPermission() {
        // Only callable after a deliberate user tap while the phone app is open.
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        else if manager.authorizationStatus == .authorizedWhenInUse { manager.requestAlwaysAuthorization() }
    }

    func configure(path: String, metadata: String, language: String) async throws {
        guard FileManager.default.fileExists(atPath: path) else { throw QelviNativeError.unavailable }
        // Allow the location journal to be written after the phone has been unlocked
        // once since boot, even when the screen locks during a trip.
        for file in [path, path + "-wal", path + "-shm", path + "-journal"] where FileManager.default.fileExists(atPath: file) {
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: file)
        }
        defaults.set(path, forKey: pathKey)
        defaults.set(metadata, forKey: metadataKey)
        defaults.set(language, forKey: languageKey)
        let active = try journal().active()
        if let active {
            await present(active, status: stateFor(active))
        } else {
            ceaseLocation()
            var state = lastState
            if state.isRecording { state = QelviSharedState() }
            state.language = language
            state.canStart = permitted(inBackground: true) && (try? readyMetadata()) != nil
            state.updatedAt = Date()
            lastState = state
            await writer.publish(state)
        }
    }

    func isRunning() -> Bool { managerStarted && currentID != nil }

    func resumeExisting(id: String) async throws {
        let store = try journal()
        guard let trip = try store.active(), trip.id == id else { throw QelviNativeError.staleTrip }
        if currentID == id && managerStarted { return }
        // While-in-use location is sufficient for a user-started, foreground trip.
        guard permitted(inBackground: UIApplication.shared.applicationState == .background) else { throw QelviNativeError.permission }
        beginLocation(trip.id)
        await present(trip, status: stateFor(trip), force: true, allowCreate: UIApplication.shared.applicationState != .background)
    }

    @available(iOS 17.0, *)
    func startFromIntent() async throws {
        // An external start is only attempted with explicit Always authorization;
        // never request permissions or silently create a trip in the widget.
        guard permitted(inBackground: true) else { throw QelviNativeError.permission }
        let store = try journal()
        let trip = try store.begin(metadata: readyMetadata())
        beginLocation(trip.id)
        await present(trip, status: "searching", force: true, allowCreate: true)
    }

    func finish(expectedID: String) async throws {
        let store = try journal()
        guard let active = try store.active(), active.id == expectedID else { throw QelviNativeError.staleTrip }
        let ended = try store.finish(expectedID: expectedID)
        ceaseLocation()
        await present(ended, status: "finished", force: true)
        // Dart imports this durable completed record on the next safe UI refresh.
    }

    private func beginLocation(_ id: String) {
        if currentID != id { ceaseLocation() }
        currentID = id
        managerStarted = true
        manager.startUpdatingLocation()
    }

    private func ceaseLocation() {
        if managerStarted { manager.stopUpdatingLocation() }
        managerStarted = false
        currentID = nil
    }

    private func stateFor(_ row: QelviTripRecord) -> String {
        if row.endMS != nil { return "finished" }
        guard managerStarted, currentID == row.id else { return "interrupted" }
        guard let last = row.seenMS, QelviJournal.milliseconds() - last <= 15000 else { return "searching" }
        return "active"
    }

    private func present(_ row: QelviTripRecord, status: String, force: Bool = false, allowCreate: Bool = false) async {
        var state = QelviSharedState()
        state.tripID = row.id
        state.startDate = row.startDate
        state.endDate = row.endDate
        state.meters = row.meters
        state.status = status
        state.language = language
        state.canStart = permitted(inBackground: true) && (try? readyMetadata()) != nil
        state.updatedAt = Date()
        lastState = state
        await writer.publish(state, force: force, allowCreate: allowCreate)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let id = currentID, managerStarted else { return }
        do {
            let store = try journal()
            var latest: QelviTripRecord?
            for loc in locations.sorted(by: { $0.timestamp < $1.timestamp }) {
                latest = try store.record(id: id, location: loc)
            }
            guard let row = latest, row.id == id, row.endMS == nil else {
                ceaseLocation()
                return
            }
            let signal = stateFor(row)
            // Widget/ActivityKit updates are throttled, the GPS journal is not.
            if signal != lastSignalState || Date().timeIntervalSince(widgetRefreshAt) >= 10 {
                widgetRefreshAt = Date()
                lastSignalState = signal
                Task { @MainActor in
                    guard self.currentID == id, self.managerStarted else { return }
                    await self.present(row, status: signal)
                }
            }
        } catch { NSLog("Qelvi GPS journal write failed: %@", error.localizedDescription) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard let id = currentID, let row = try? journal().active(), row.id == id else { return }
        let denied = (error as? CLError)?.code == .denied
        if denied { ceaseLocation() }
        Task { @MainActor in
            guard let active = try? self.journal().active(), active.id == id else { return }
            await self.present(active, status: denied ? "interrupted" : "searching", force: true)
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if managerStarted && (manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted) {
            ceaseLocation()
        }
        // During initialization this callback can arrive before Flutter has opened SQLite.
        Task { @MainActor in
            guard let store = try? self.journal() else { return }
            do {
                if let row = try store.active() {
                    await self.present(row, status: self.stateFor(row), force: true)
                } else {
                    var state = self.lastState
                    if state.isRecording { state = QelviSharedState() }
                    state.language = self.language
                    state.canStart = self.permitted(inBackground: true) && (try? self.readyMetadata()) != nil
                    state.updatedAt = Date()
                    self.lastState = state
                    await self.writer.publish(state, force: true)
                }
            } catch { NSLog("Qelvi permission refresh: %@", error.localizedDescription) }
        }
    }
}
