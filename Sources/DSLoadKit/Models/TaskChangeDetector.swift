import Foundation

/// Compare deux relevés successifs de tâches pour déclencher les notifications
/// (« Film.mkv est terminé »). Le premier relevé ne produit aucun évènement.
public struct TaskChangeDetector: Sendable {
    public enum Event: Equatable, Sendable {
        case completed(DownloadTask)
        case failed(DownloadTask)
        case added(DownloadTask)
    }

    private var known: [String: DownloadTask.Status]?

    public init() {}

    public mutating func update(with tasks: [DownloadTask]) -> [Event] {
        defer { known = Dictionary(tasks.map { ($0.id, $0.status) }, uniquingKeysWith: { _, last in last }) }
        guard let known else { return [] }
        var events: [Event] = []
        for task in tasks {
            guard let previous = known[task.id] else {
                events.append(.added(task))
                // Petite tâche ajoutée et terminée entre deux relevés.
                if task.status.isComplete { events.append(.completed(task)) }
                continue
            }
            if task.status.isComplete, !previous.isComplete { events.append(.completed(task)) }
            if task.status == .error, previous != .error { events.append(.failed(task)) }
        }
        return events
    }
}
