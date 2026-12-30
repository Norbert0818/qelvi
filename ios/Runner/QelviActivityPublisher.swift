import Foundation
import WidgetKit
import ActivityKit
import UIKit

@MainActor
final class QelviActivityPublisher {
    private var lastWidgetReload = Date.distantPast
    private var lastActivityUpdate = Date.distantPast
    private var previous: QelviSharedState?
    private var pending: Task<Void, Never>?

    // Rendering must never block or roll back the actual journal.
    func publish(_ state: QelviSharedState, force: Bool = false, allowCreate: Bool = false) async {
        let changed = previous?.status != state.status || previous?.tripID != state.tripID ||
            previous?.canStart != state.canStart || previous?.language != state.language
        let now = Date()
        previous = state
        state.save()
        if changed || force || now.timeIntervalSince(lastWidgetReload) >= 60 {
            lastWidgetReload = now
            WidgetCenter.shared.reloadTimelines(ofKind: QelviSharedState.widgetKind)
        }
        guard #available(iOS 16.2, *),
              changed || force || now.timeIntervalSince(lastActivityUpdate) >= 10 else { return }
        lastActivityUpdate = now
        let earlier = pending
        let job = Task { @MainActor in
            await earlier?.value
            await self.updateActivity(state, allowCreate: allowCreate)
        }
        pending = job
        await job.value
    }

    @available(iOS 16.2, *)
    private func updateActivity(_ state: QelviSharedState, allowCreate: Bool) async {
        let content = ActivityContent(state: QelviActivityAttributes.ContentState(snapshot: state),
            staleDate: state.isRecording ? Date().addingTimeInterval(45) : nil)
        for previous in Activity<QelviActivityAttributes>.activities {
            if !state.isRecording || previous.attributes.tripID != state.tripID {
                // Don't show the last trip's metrics on a different trip.
                if previous.attributes.tripID == state.tripID && state.endDate != nil {
                    await previous.end(content, dismissalPolicy: .after(Date().addingTimeInterval(20)))
                } else {
                    await previous.end(nil, dismissalPolicy: .immediate)
                }
            }
        }
        guard state.isRecording, let id = state.tripID else { return }
        if let activity = Activity<QelviActivityAttributes>.activities.first(where: { $0.attributes.tripID == id }) {
            await activity.update(content)
        } else if allowCreate && ActivityAuthorizationInfo().areActivitiesEnabled {
            do {
                _ = try Activity<QelviActivityAttributes>.request(
                    attributes: QelviActivityAttributes(tripID: id), content: content, pushType: nil)
            } catch {
                // GPS continues if the OS denies or limits Live Activities.
                NSLog("Qelvi Live Activity unavailable: %@", error.localizedDescription)
            }
        }
    }
}
