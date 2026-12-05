#if os(iOS) && canImport(ActivityKit)
import ActivityKit
import Foundation

/// Live Activity (écran verrouillé + Dynamic Island) des téléchargements en cours.
/// La date de fin estimée permet au système d'animer la progression tout seul,
/// même quand l'app est suspendue.
struct DownloadActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var nasName: String
        var activeCount: Int
        var progress: Double
        var speed: Int64
        var startDate: Date
        var estimatedEnd: Date?
    }

    var startedAt: Date
}
#endif
