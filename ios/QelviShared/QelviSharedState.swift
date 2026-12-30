import Foundation

// Only display data is shared with the widget, never route coordinates or driver details.
struct QelviSharedState: Codable, Hashable {
    static let groupID = "group.com.solyomnorbert.qelvi"
    static let widgetKind = "QelviTripWidget"
    static let storageKey = "qelvi.trip.presentation.v1"

    var tripID: String?
    var startDate: Date?
    var meters: Double = 0
    var endDate: Date?
    var updatedAt = Date()
    var status = "idle" // idle, searching, active, interrupted, finished
    var language = "en"
    var canStart = false
    var isRecording: Bool { tripID != nil && endDate == nil }

    static func load() -> Self {
        guard let data = UserDefaults(suiteName: groupID)?.data(forKey: storageKey),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults(suiteName: Self.groupID)?.set(data, forKey: Self.storageKey)
    }

    var distanceText: String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: language)
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        formatter.numberStyle = .decimal
        return (formatter.string(from: NSNumber(value: max(0, meters) / 1000.0)) ?? "0.00") + " km"
    }

    var elapsedText: String {
        guard let startDate else { return "00:00:00" }
        let seconds = max(0, Int((endDate ?? Date()).timeIntervalSince(startDate)))
        return String(format: "%02d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60)
    }

    func label(_ key: String) -> String {
        let words: [String: [String]] = [
            "idle": ["Ready", "Indulásra kész", "Pregătit"],
            "active": ["Recording", "Mérés aktív", "Înregistrare"],
            "searching": ["Waiting for GPS", "GPS keresése", "Caută GPS"],
            "interrupted": ["Check GPS", "GPS ellenőrzése", "Verifică GPS"],
            "finished": ["Trip saved", "Út mentve", "Traseu salvat"],
            "start": ["START", "START", "START"],
            "stop": ["STOP", "STOP", "STOP"],
            "setup": ["Open Qelvi to set up", "Beállítás a Qelviben", "Configurează în Qelvi"],
            "permission": ["Allow location in settings", "Helyengedély a beállításokban", "Permite locația în setări"]
        ]
        let i = language == "hu" ? 1 : (language == "ro" ? 2 : 0)
        return words[key]?[i] ?? key
    }
}
