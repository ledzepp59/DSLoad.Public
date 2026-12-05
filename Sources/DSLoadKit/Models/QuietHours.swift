import Foundation

/// Mode nuit : les téléchargements sont mis en pause pendant une plage horaire (ex. 23 h → 7 h),
/// et/ou pendant les appels, puis repris automatiquement.
public struct QuietHours: Codable, Equatable, Sendable {
    public var enabled: Bool
    /// Début et fin, en minutes depuis minuit. Une plage peut passer minuit (23:00 → 07:00).
    public var start: Int
    public var end: Int
    /// Pause pendant les appels (caméra utilisée sur Mac, appel en cours sur iPhone).
    public var pauseDuringCalls: Bool

    public init(enabled: Bool = false, start: Int = 23 * 60, end: Int = 7 * 60, pauseDuringCalls: Bool = false) {
        self.enabled = enabled
        self.start = start
        self.end = end
        self.pauseDuringCalls = pauseDuringCalls
    }

    public init(from decoder: Decoder) throws {
        let defaults = QuietHours()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? defaults.enabled
        start = try c.decodeIfPresent(Int.self, forKey: .start) ?? defaults.start
        end = try c.decodeIfPresent(Int.self, forKey: .end) ?? defaults.end
        pauseDuringCalls = try c.decodeIfPresent(Bool.self, forKey: .pauseDuringCalls) ?? defaults.pauseDuringCalls
    }

    /// La plage horaire est-elle en cours à cette date ?
    public func isActive(at date: Date, calendar: Calendar = .current) -> Bool {
        guard enabled, start != end else { return false }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        return start < end ? (minute >= start && minute < end) : (minute >= start || minute < end)
    }

    /// Prochaine fin de plage après cette date.
    public func nextEnd(after date: Date, calendar: Calendar = .current) -> Date {
        let today = calendar.date(bySettingHour: end / 60, minute: end % 60, second: 0, of: date) ?? date
        return today > date ? today : (calendar.date(byAdding: .day, value: 1, to: today) ?? today)
    }

    /// « 07:00 » : heure de fin, pour les messages.
    public var endLabel: String { String(format: "%02d:%02d", end / 60, end % 60) }
}

/// Décide quelles tâches mettre en pause ou reprendre. DSLoad ne reprend que les tâches qu'il a
/// lui-même mises en pause : une tâche suspendue à la main le reste.
public enum AutoPause {
    public struct Plan: Equatable, Sendable {
        public var pause: [String]
        public var resume: [String]
        /// Tâches suspendues par DSLoad après ce plan.
        public var paused: Set<String>
    }

    public static func plan(tasks: [DownloadTask], paused: Set<String>, shouldPause: Bool) -> Plan {
        let existing = Set(tasks.map(\.id))
        if shouldPause {
            let toPause = tasks.filter(\.status.canPause).map(\.id)
            return Plan(pause: toPause, resume: [], paused: paused.intersection(existing).union(toPause))
        }
        let toResume = tasks.filter { paused.contains($0.id) && $0.status == .paused }.map(\.id)
        return Plan(pause: [], resume: toResume, paused: [])
    }
}
