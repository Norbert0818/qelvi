import SwiftUI
import WidgetKit
import ActivityKit
import AppIntents

struct QelviEntry: TimelineEntry {
    let date: Date
    let snapshot: QelviSharedState
}

struct QelviProvider: TimelineProvider {
    func placeholder(in context: Context) -> QelviEntry {
        var sample = QelviSharedState()
        sample.tripID = "preview"
        sample.startDate = Date().addingTimeInterval(-3200)
        sample.meters = 24820
        sample.status = "active"
        return QelviEntry(date: Date(), snapshot: sample)
    }
    func getSnapshot(in context: Context, completion: @escaping (QelviEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : QelviEntry(date: Date(), snapshot: .load()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<QelviEntry>) -> Void) {
        let now = Date()
        let state = QelviSharedState.load()
        completion(Timeline(entries: [QelviEntry(date: now, snapshot: state)],
                            policy: .after(now.addingTimeInterval(state.isRecording ? 60 : 900))))
    }
}

private struct QelviElapsed: View {
    let state: QelviSharedState
    var body: some View {
        if state.isRecording, let start = state.startDate {
            Text(start, style: .timer).monospacedDigit()
        } else {
            Text(state.elapsedText).monospacedDigit()
        }
    }
}

private struct QelviSignal: View {
    let state: QelviSharedState
    let stale: Bool
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(stale || state.status == "interrupted" ? Color.orange :
                (state.isRecording ? (state.status == "searching" ? Color.orange : Color.green) : Color.gray))
                .frame(width: 7, height: 7)
            Text(state.label(stale ? "interrupted" : state.status))
                .font(.caption2.weight(.semibold))
                .lineLimit(1).minimumScaleFactor(0.65)
        }
    }
}

@available(iOS 17.0, *)
private struct QelviActions: View {
    let state: QelviSharedState
    var body: some View {
        HStack(spacing: 6) {
            Button(intent: QelviStartTripIntent()) {
                Label(state.label("start"), systemImage: "play.fill")
                    .font(.system(size: 10, weight: .bold))
                    .lineLimit(1).minimumScaleFactor(0.65)
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .background(Color.green.opacity(state.canStart && !state.isRecording ? 0.22 : 0.08), in: RoundedRectangle(cornerRadius: 9))
            }
            .disabled(state.isRecording || !state.canStart)
            .foregroundStyle(state.canStart && !state.isRecording ? Color.green : Color.secondary)
            .accessibilityLabel(Text(state.label("start")))
            Button(intent: QelviStopTripIntent(tripID: state.tripID ?? "")) {
                Label(state.label("stop"), systemImage: "stop.fill")
                    .font(.system(size: 10, weight: .bold))
                    .lineLimit(1).minimumScaleFactor(0.65)
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .background(Color.red.opacity(state.isRecording ? 0.22 : 0.08), in: RoundedRectangle(cornerRadius: 9))
            }
            .disabled(!state.isRecording)
            .foregroundStyle(state.isRecording ? Color.red : Color.secondary)
            .accessibilityLabel(Text(state.label("stop")))
        }
        .buttonStyle(.plain)
    }
}

private struct QelviWidgetView: View {
    let entry: QelviEntry
    var state: QelviSharedState { entry.snapshot }
    private var stale: Bool {
        state.isRecording && Date().timeIntervalSince(state.updatedAt) > 60
    }
    var body: some View {
        if #available(iOS 17.0, *) {
            content.containerBackground(for: .widget) { Color(uiColor: .secondarySystemBackground) }
        } else {
            content.padding(12).background(Color(uiColor: .secondarySystemBackground))
        }
    }
    private var content: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Image(systemName: "location.fill").foregroundStyle(.teal)
                Text("Qelvi").font(.caption.weight(.bold))
                Spacer(minLength: 0)
            }
            QelviSignal(state: state, stale: stale)
            Spacer(minLength: 0)
            Text(state.distanceText)
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.60)
            QelviElapsed(state: state)
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.6)
            if #available(iOS 17.0, *) {
                QelviActions(state: state)
                if !state.canStart && !state.isRecording {
                    Text(state.label("setup")).font(.system(size: 9)).lineLimit(1).minimumScaleFactor(0.7)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

struct QelviTripWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: QelviSharedState.widgetKind, provider: QelviProvider()) { entry in
            QelviWidgetView(entry: entry)
        }
        .configurationDisplayName("Qelvi Trip")
        .description("Trip distance, elapsed time and quick recording controls.")
        .supportedFamilies([.systemSmall])
    }
}

@available(iOS 16.2, *)
private struct QelviActivityPanel: View {
    let state: QelviSharedState
    let stale: Bool
    var body: some View {
        HStack(spacing: 13) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "location.fill").foregroundStyle(.mint)
                    Text("Qelvi").font(.subheadline.bold())
                    QelviSignal(state: state, stale: stale)
                }
                HStack(alignment: .firstTextBaseline, spacing: 13) {
                    Text(state.distanceText).font(.system(size: 26, weight: .bold, design: .rounded))
                    QelviElapsed(state: state).font(.system(size: 18, weight: .semibold, design: .rounded))
                }
                .lineLimit(1).minimumScaleFactor(0.60)
            }
            Spacer(minLength: 0)
            if #available(iOS 17.0, *), state.isRecording, let id = state.tripID {
                Button(intent: QelviStopTripIntent(tripID: id)) {
                    VStack(spacing: 3) {
                        Image(systemName: "stop.fill").font(.title3.bold())
                        Text(state.label("stop")).font(.caption2.bold())
                    }
                    .frame(width: 56, height: 50)
                    .background(Color.red.opacity(0.8), in: RoundedRectangle(cornerRadius: 13))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14).foregroundStyle(.white)
    }
}

@available(iOS 16.2, *)
struct QelviTripActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: QelviActivityAttributes.self) { context in
            QelviActivityPanel(state: context.state.snapshot, stale: context.isStale)
                .activityBackgroundTint(Color.black.opacity(0.84))
                .activitySystemActionForegroundColor(Color.white)
        } dynamicIsland: { context in
            let state = context.state.snapshot
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("Qelvi", systemImage: "location.fill").font(.caption.bold()).foregroundStyle(.mint)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    QelviSignal(state: state, stale: context.isStale)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 10) {
                        Text(state.distanceText).font(.title2.bold()).monospacedDigit()
                        Spacer(minLength: 0)
                        QelviElapsed(state: state).font(.headline)
                        if #available(iOS 17.0, *), state.isRecording, let id = state.tripID {
                            Button(intent: QelviStopTripIntent(tripID: id)) {
                                Image(systemName: "stop.fill").foregroundStyle(.red)
                            }.buttonStyle(.plain).accessibilityLabel(Text(state.label("stop")))
                        }
                    }.lineLimit(1).minimumScaleFactor(0.65)
                }
            } compactLeading: {
                Text(String(format: "%.1f km", state.meters / 1000))
                    .font(.caption2.bold()).monospacedDigit().foregroundStyle(.mint).lineLimit(1).minimumScaleFactor(0.7)
            } compactTrailing: {
                QelviElapsed(state: state).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.65)
                    .frame(maxWidth: 64)
            } minimal: {
                Image(systemName: "location.fill").foregroundStyle(context.isStale ? .orange : .mint)
            }
            .keylineTint(.mint)
        }
    }
}

@main
struct QelviWidgets: WidgetBundle {
    var body: some Widget {
        QelviTripWidget()
        QelviTripActivity()
    }
}
