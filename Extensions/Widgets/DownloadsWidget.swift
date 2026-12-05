import AppIntents
import DSLoadKit
import SwiftUI
import WidgetKit

@main
struct DSLoadWidgets: WidgetBundle {
    var body: some Widget {
        DownloadsWidget()
        #if os(iOS)
        DownloadLiveActivity()
        #endif
    }
}

struct DownloadsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: SharedEnvironment.identifier + ".downloads", provider: DownloadsProvider()) { entry in
            DownloadsWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    LinearGradient(
                        colors: [Color.accentColor.opacity(0.18), Color.accentColor.opacity(0.04)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                }
                .widgetURL(URL(string: "dsload://show"))
        }
        .configurationDisplayName("Téléchargements")
        .description("Progression en direct de vos téléchargements sur les NAS.")
        .supportedFamilies(Self.families)
    }

    private static var families: [WidgetFamily] {
        #if os(iOS)
        [.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular, .accessoryInline]
        #else
        [.systemSmall, .systemMedium, .systemLarge]
        #endif
    }
}

// MARK: - Vues

struct DownloadsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: DownloadsEntry

    private var snapshot: DownloadsSnapshot { entry.snapshot }

    var body: some View {
        switch family {
        case .systemSmall: SmallView(entry: entry)
        case .systemMedium: ListView(entry: entry, limit: 2, showsNAS: false)
        case .systemLarge: ListView(entry: entry, limit: 5, showsNAS: true)
        #if os(iOS)
        case .accessoryCircular: CircularView(snapshot: snapshot)
        case .accessoryRectangular: RectangularView(entry: entry)
        case .accessoryInline: InlineView(snapshot: snapshot)
        #endif
        default: SmallView(entry: entry)
        }
    }
}

/// Barre de progression animée en continu par le système grâce à la date de fin estimée.
struct LiveProgressBar: View {
    let item: DownloadsSnapshot.Item
    let date: Date

    var body: some View {
        if let range = Self.interval(for: item, at: date) {
            ProgressView(timerInterval: range, countsDown: false) {
                EmptyView()
            } currentValueLabel: {
                EmptyView()
            }
            .progressViewStyle(.linear)
        } else {
            ProgressView(value: item.progress ?? 0)
                .progressViewStyle(.linear)
        }
    }

    /// Intervalle fictif dont la position actuelle correspond à la progression réelle.
    static func interval(for item: DownloadsSnapshot.Item, at date: Date) -> ClosedRange<Date>? {
        guard item.isActive, let progress = item.progress, let remaining = item.remaining, remaining > 0, progress < 1 else { return nil }
        let elapsed = remaining * progress / max(1 - progress, 0.001)
        return date.addingTimeInterval(-elapsed)...date.addingTimeInterval(remaining)
    }
}

/// Temps restant, décompté à la seconde par le système.
struct Countdown: View {
    let end: Date?
    let date: Date

    var body: some View {
        if let end, end > date {
            Text(timerInterval: date...end, countsDown: true)
                .monospacedDigit()
        } else {
            Text("—")
        }
    }
}

private struct SmallView: View {
    let entry: DownloadsEntry

    var body: some View {
        let snapshot = entry.snapshot
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(.tint)
                Text("DSLoad").font(.caption.weight(.semibold))
                Spacer()
                Button(intent: WidgetRefreshIntent()) {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }

            if snapshot.active.isEmpty {
                Spacer()
                Image(systemName: "checkmark.circle")
                    .font(.title)
                    .foregroundStyle(.green)
                Text("Aucun téléchargement en cours")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                UpdatedLabel(entry: entry)
            } else {
                Gauge(value: snapshot.overallProgress ?? 0) {
                    EmptyView()
                } currentValueLabel: {
                    Text("\(snapshot.active.count)")
                        .font(.title2.weight(.bold))
                }
                .gaugeStyle(.accessoryCircularCapacity)
                .tint(.accentColor)
                .frame(maxWidth: .infinity)
                Text(Formatting.speed(snapshot.totalSpeed))
                    .font(.headline)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity)
                HStack(spacing: 3) {
                    Image(systemName: "clock")
                    Countdown(end: snapshot.estimatedCompletion(at: entry.date), date: entry.date)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

private struct ListView: View {
    let entry: DownloadsEntry
    let limit: Int
    let showsNAS: Bool

    var body: some View {
        let snapshot = entry.snapshot
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(.tint)
                if snapshot.active.isEmpty {
                    Text("Aucun téléchargement en cours").font(.subheadline.weight(.semibold))
                } else {
                    Text(Formatting.speed(snapshot.totalSpeed))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                    Text("· \(snapshot.active.count) en cours")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Controls(hasActive: !snapshot.active.isEmpty, hasPaused: snapshot.items.contains { $0.status == DownloadTask.Status.paused.localizedName })
            }

            let items = Array(snapshot.items.prefix(limit))
            if items.isEmpty {
                Spacer()
                Text("Envoyez un lien depuis Safari ou DSLoad pour commencer.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                ForEach(items) { item in
                    ItemRow(item: item, date: entry.date)
                }
                Spacer(minLength: 0)
            }

            if showsNAS, !snapshot.nasStatus.isEmpty {
                NASStrip(status: snapshot.nasStatus)
            }
            UpdatedLabel(entry: entry)
        }
    }
}

private struct ItemRow: View {
    let item: DownloadsSnapshot.Item
    let date: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(item.title)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if item.isActive {
                    Countdown(end: item.estimatedEnd(from: date), date: date)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text(item.status)
                        .font(.caption2)
                        .foregroundStyle(item.isError ? .red : (item.isComplete ? .green : .secondary))
                }
            }
            if item.isActive || item.status == DownloadTask.Status.paused.localizedName {
                LiveProgressBar(item: item, date: date)
                    .tint(item.isActive ? Color.accentColor : .orange)
            }
        }
    }
}

private struct Controls: View {
    let hasActive: Bool
    let hasPaused: Bool

    var body: some View {
        HStack(spacing: 10) {
            if hasActive {
                Button(intent: WidgetPauseAllIntent()) {
                    Image(systemName: "pause.fill")
                }
                .accessibilityLabel("Tout mettre en pause")
            } else if hasPaused {
                Button(intent: WidgetResumeAllIntent()) {
                    Image(systemName: "play.fill")
                }
                .accessibilityLabel("Tout reprendre")
            }
            Button(intent: WidgetRefreshIntent()) {
                Image(systemName: "arrow.clockwise")
            }
            .accessibilityLabel("Actualiser")
        }
        .font(.caption)
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }
}

private struct NASStrip: View {
    let status: [DownloadsSnapshot.NASStatus]

    var body: some View {
        HStack(spacing: 10) {
            ForEach(status, id: \.name) { nas in
                HStack(spacing: 4) {
                    Circle()
                        .fill(nas.isReachable ? Color.green : Color.orange)
                        .frame(width: 6, height: 6)
                    Text(nas.model ?? nas.name)
                        .lineLimit(1)
                }
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
}

private struct UpdatedLabel: View {
    let entry: DownloadsEntry

    var body: some View {
        if entry.snapshot.updatedAt > .distantPast {
            Text("Relevé \(Text(entry.snapshot.updatedAt, style: .relative))")
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
        }
    }
}

#if os(iOS)
private struct CircularView: View {
    let snapshot: DownloadsSnapshot

    var body: some View {
        if snapshot.active.isEmpty {
            Image(systemName: "checkmark.circle")
                .font(.title2)
        } else {
            Gauge(value: snapshot.overallProgress ?? 0) {
                Image(systemName: "arrow.down")
            } currentValueLabel: {
                Text("\(snapshot.active.count)")
            }
            .gaugeStyle(.accessoryCircular)
        }
    }
}

private struct RectangularView: View {
    let entry: DownloadsEntry

    var body: some View {
        if let lead = entry.snapshot.active.first {
            VStack(alignment: .leading, spacing: 2) {
                Text(lead.title).font(.headline).lineLimit(1)
                LiveProgressBar(item: lead, date: entry.date)
                HStack {
                    Text(Formatting.speed(entry.snapshot.totalSpeed))
                    Spacer()
                    Countdown(end: lead.estimatedEnd(from: entry.date), date: entry.date)
                }
                .font(.caption)
            }
        } else {
            Label("Aucun téléchargement", systemImage: "checkmark.circle")
        }
    }
}

private struct InlineView: View {
    let snapshot: DownloadsSnapshot

    var body: some View {
        if snapshot.active.isEmpty {
            Label("DSLoad : rien en cours", systemImage: "checkmark.circle")
        } else {
            Label("\(snapshot.active.count) · \(Formatting.speed(snapshot.totalSpeed))", systemImage: "arrow.down.circle")
        }
    }
}
#endif
