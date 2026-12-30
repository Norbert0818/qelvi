import AppIntents
import Foundation

// Both targets compile these exact definitions. LiveActivityIntent requests
// execution in the host app process, where Core Location and the journal live.
@available(iOS 17.0, *)
struct QelviStartTripIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Start Qelvi trip"
    static var description = IntentDescription("Starts recording a trip using the saved vehicle and driver.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        #if QELVI_WIDGET_EXTENSION
        throw NSError(domain: "Qelvi", code: 1, userInfo: [NSLocalizedDescriptionKey: "Open Qelvi on your phone first."])
        #else
        try await QelviNativeTracker.shared.startFromIntent()
        #endif
        return .result(dialog: "Trip started. Waiting for GPS.")
    }
}

@available(iOS 17.0, *)
struct QelviStopTripIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Stop Qelvi trip"
    static var description = IntentDescription("Stops and saves the displayed trip locally.")
    static var openAppWhenRun = false

    @Parameter(title: "Trip ID")
    var tripID: String

    init() {}
    init(tripID: String) { self.tripID = tripID }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        #if QELVI_WIDGET_EXTENSION
        throw NSError(domain: "Qelvi", code: 1, userInfo: [NSLocalizedDescriptionKey: "Open Qelvi on your phone to stop the trip."])
        #else
        try await QelviNativeTracker.shared.finish(expectedID: tripID)
        #endif
        return .result(dialog: "Trip saved locally.")
    }
}
