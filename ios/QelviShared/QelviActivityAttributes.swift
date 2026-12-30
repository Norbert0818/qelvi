import ActivityKit
import Foundation

@available(iOS 16.2, *)
struct QelviActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var snapshot: QelviSharedState
    }
    var tripID: String
}
