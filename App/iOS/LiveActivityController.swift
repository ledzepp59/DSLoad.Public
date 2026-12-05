import ActivityKit
import DSLoadKit
import Foundation

/// Démarre, met à jour et termine la Live Activity selon les téléchargements actifs.
@MainActor
final class LiveActivityController {
    static let shared = LiveActivityController()

    private var activity: Activity<DownloadActivityAttributes>?
    private var lastState: DownloadActivityAttributes.ContentState?
    private var lastUpdate = Date.distantPast

    func update(with snapshot: DownloadsSnapshot) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let active = snapshot.active

        guard let lead = active.first else {
            self.end()
            return
        }

        let progress = lead.progress ?? 0
        // Date de début fictive pour que ProgressView(timerInterval:) parte de la progression actuelle.
        var start = Date()
        var estimatedEnd: Date?
        if let remaining = lead.remaining, remaining > 0, progress < 1 {
            let elapsed = remaining * progress / max(1 - progress, 0.001)
            start = Date().addingTimeInterval(-elapsed)
            estimatedEnd = Date().addingTimeInterval(remaining)
        }
        let state = DownloadActivityAttributes.ContentState(
            title: lead.title,
            nasName: lead.nasName,
            activeCount: active.count,
            progress: progress,
            speed: snapshot.totalSpeed,
            startDate: start,
            estimatedEnd: estimatedEnd
        )

        let content = ActivityContent(state: state, staleDate: estimatedEnd?.addingTimeInterval(120) ?? Date().addingTimeInterval(600))
        if let activity {
            // Limiter les mises à jour (budget système) : changement de fichier ou toutes les 10 s.
            let titleChanged = lastState?.title != state.title || lastState?.activeCount != state.activeCount
            guard titleChanged || Date().timeIntervalSince(lastUpdate) > 10 else { return }
            lastState = state
            lastUpdate = Date()
            Task { await activity.update(content) }
        } else {
            do {
                activity = try Activity.request(attributes: DownloadActivityAttributes(startedAt: Date()), content: content)
                lastState = state
                lastUpdate = Date()
            } catch {
                activity = nil
            }
        }
    }

    private func end() {
        guard let activity else { return }
        self.activity = nil
        lastState = nil
        Task { await activity.end(nil, dismissalPolicy: .default) }
    }
}
