import AppIntents
import DSLoadKit
import Foundation
import WidgetKit

/// Boutons interactifs des widgets : exécutés dans l'extension, directement auprès des NAS.
enum WidgetActions {
    static func perform(_ action: DownloadStationService.Action, where predicate: @escaping @Sendable (DownloadTask) -> Bool) async -> Int {
        let settings = SharedEnvironment.loadSettings()
        var count = 0
        for nas in settings.nasList {
            let connection = SharedEnvironment.headlessConnection(for: nas)
            if let tasks = try? await connection.listTasks() {
                let ids = tasks.filter(predicate).map(\.id)
                if !ids.isEmpty, (try? await connection.perform(action, ids: ids)) != nil { count += ids.count }
            }
            await connection.release()
        }
        _ = await LiveFetcher.fetch()
        return count
    }
}

struct WidgetPauseAllIntent: AppIntent {
    static let title: LocalizedStringResource = "Tout mettre en pause"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        _ = await WidgetActions.perform(.pause) { $0.status.canPause }
        return .result()
    }
}

struct WidgetResumeAllIntent: AppIntent {
    static let title: LocalizedStringResource = "Tout reprendre"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        _ = await WidgetActions.perform(.resume) { $0.status == .paused }
        return .result()
    }
}

struct WidgetRefreshIntent: AppIntent {
    static let title: LocalizedStringResource = "Actualiser"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        _ = await LiveFetcher.fetch()
        return .result()
    }
}
