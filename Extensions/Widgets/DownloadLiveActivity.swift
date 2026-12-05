#if os(iOS)
import ActivityKit
import DSLoadKit
import SwiftUI
import WidgetKit

/// Live Activity : écran verrouillé et Dynamic Island. La barre et le décompte sont animés
/// par le système à partir de la date de fin estimée, même quand l'app est suspendue.
struct DownloadLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            LockScreenActivityView(state: context.state)
                .padding(16)
                .activityBackgroundTint(Color.black.opacity(0.35))
                .widgetURL(URL(string: "dsload://show"))
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("\(state.activeCount)", systemImage: "arrow.down.circle.fill")
                        .font(.headline)
                        .foregroundStyle(.tint)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(Formatting.speed(state.speed))
                        .font(.headline)
                        .monospacedDigit()
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(state.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        ActivityProgress(state: state)
                        HStack {
                            Text(state.nasName)
                            Spacer()
                            if let end = state.estimatedEnd {
                                Text(timerInterval: Date()...end, countsDown: true).monospacedDigit()
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            } compactLeading: {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(.tint)
            } compactTrailing: {
                if let end = state.estimatedEnd {
                    Text(timerInterval: Date()...end, countsDown: true)
                        .monospacedDigit()
                        .frame(maxWidth: 52)
                } else {
                    Text(Formatting.percent(state.progress))
                }
            } minimal: {
                if let end = state.estimatedEnd {
                    ProgressView(timerInterval: state.startDate...end, countsDown: false) {
                        EmptyView()
                    } currentValueLabel: {
                        Image(systemName: "arrow.down")
                    }
                    .progressViewStyle(.circular)
                } else {
                    Image(systemName: "arrow.down.circle.fill")
                }
            }
            .widgetURL(URL(string: "dsload://show"))
        }
    }
}

private struct ActivityProgress: View {
    let state: DownloadActivityAttributes.ContentState

    var body: some View {
        if let end = state.estimatedEnd, end > state.startDate {
            ProgressView(timerInterval: state.startDate...end, countsDown: false) {
                EmptyView()
            } currentValueLabel: {
                EmptyView()
            }
            .tint(.accentColor)
        } else {
            ProgressView(value: state.progress)
                .tint(.accentColor)
        }
    }
}

private struct LockScreenActivityView: View {
    let state: DownloadActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(.tint)
                Text(state.activeCount > 1 ? "\(state.activeCount) téléchargements" : "Téléchargement")
                    .font(.headline)
                Spacer()
                Text(Formatting.speed(state.speed))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
            }
            Text(state.title)
                .font(.subheadline)
                .lineLimit(1)
                .truncationMode(.middle)
            ActivityProgress(state: state)
            HStack {
                Text(state.nasName)
                Spacer()
                if let end = state.estimatedEnd {
                    Text("Fin dans \(Text(timerInterval: Date()...end, countsDown: true))")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}
#endif
