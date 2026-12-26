import AppKit
import SwiftUI

/// Tells SwiftUI when something moved on.
private final class ActivityState: ObservableObject {
    @Published var activities = FileChanges.shared.activities
    func refresh() { activities = FileChanges.shared.activities }
}

/// Everything that is being copied, and what waits for its turn. Opens from the bar at the bottom of the window.
struct ActivityList: View {
    @StateObject private var state = ActivityState()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if state.activities.isEmpty { Text(text("Nothing is being copied.")).foregroundStyle(.secondary) }
            ForEach(state.activities) { row($0) }
        }
        .padding(16)
        .frame(width: 360, alignment: .leading)
        .onReceive(NotificationCenter.default.publisher(for: FileChanges.activityChanged)) { _ in state.refresh() }
    }

    private func row(_ activity: FileChanges.Activity) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text(activity.heading).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                if activity.isWaiting { ProgressView(value: 0) }
                else if let fraction = activity.fraction { ProgressView(value: fraction).tint(activity.isPaused ? .gray : .accentColor) }
                else { ProgressView().progressViewStyle(.linear) }
                Text(activity.detail).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).truncationMode(.middle)
            }
            if activity.isWaiting {
                button("play.fill", "Start Now") { activity.startNow() }
            } else {
                button(activity.isPaused ? "play.fill" : "pause.fill", activity.isPaused ? "Continue" : "Pause") { activity.isPaused.toggle() }
            }
            button("xmark", "Cancel") { activity.cancellation.cancel() }
        }
    }

    private func button(_ symbol: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 16, height: 16) }
            .buttonStyle(.bordered).buttonBorderShape(.circle).help(text(title)).accessibilityLabel(text(title))
    }
}
