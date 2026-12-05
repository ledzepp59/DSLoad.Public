import DSLoadKit
import Foundation
import WidgetKit

struct DownloadsEntry: TimelineEntry {
    let date: Date
    let snapshot: DownloadsSnapshot
    /// Données relevées à l'instant (et non projetées depuis un relevé antérieur).
    let isFresh: Bool

    static var preview: DownloadsEntry {
        let tasks = [
            DownloadTask(id: "1", title: "Film.2024.2160p.mkv", status: .downloading, size: 24_000_000_000, downloaded: 15_600_000_000, downloadSpeed: 38_000_000),
            DownloadTask(id: "2", title: "Série.S02E05.1080p.mkv", status: .downloading, size: 2_400_000_000, downloaded: 600_000_000, downloadSpeed: 12_000_000),
            DownloadTask(id: "3", title: "Archive.part1.rar", status: .waiting, size: 4_000_000_000),
            DownloadTask(id: "4", title: "Album.flac.zip", status: .finished, size: 900_000_000, downloaded: 900_000_000),
        ]
        let snapshot = DownloadsSnapshot.make(
            from: [(nasName: "Bureau", tasks: tasks)],
            nasStatus: [
                .init(name: "Bureau", model: "DS1621+", isReachable: true),
                .init(name: "Salon", model: "DS418", isReachable: true),
                .init(name: "Grenier", model: "DS418play", isReachable: true),
            ]
        )
        return DownloadsEntry(date: Date(), snapshot: snapshot, isFresh: true)
    }
}

/// Alimente les widgets :
/// 1. relève directement l'état des NAS (identifiants dans le Trousseau partagé) ;
/// 2. à défaut, lit le dernier instantané écrit par l'app ;
/// 3. ajoute des entrées projetées minute par minute à partir du débit, pour que la
///    progression avance entre deux relevés.
struct DownloadsProvider: TimelineProvider {
    func placeholder(in context: Context) -> DownloadsEntry { .preview }

    func getSnapshot(in context: Context, completion: @escaping (DownloadsEntry) -> Void) {
        if context.isPreview {
            completion(.preview)
            return
        }
        let snapshot = DownloadsSnapshot.read(from: SharedEnvironment.containerURL)
        completion(DownloadsEntry(date: Date(), snapshot: snapshot, isFresh: false))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<DownloadsEntry>) -> Void) {
        Task {
            let live = await LiveFetcher.fetch()
            let snapshot = live ?? DownloadsSnapshot.read(from: SharedEnvironment.containerURL)
            completion(Self.timeline(for: snapshot, fresh: live != nil, now: Date()))
        }
    }

    static func timeline(for snapshot: DownloadsSnapshot, fresh: Bool, now: Date) -> Timeline<DownloadsEntry> {
        let age = now.timeIntervalSince(snapshot.updatedAt)
        // Ne pas extrapoler un relevé trop ancien : l'état réel a pu changer.
        let canProject = age < 30 * 60
        var entries = [DownloadsEntry(date: now, snapshot: canProject ? snapshot.projected(to: now) : snapshot, isFresh: fresh)]

        if canProject, !snapshot.active.isEmpty {
            for minute in 1...20 {
                let date = now.addingTimeInterval(TimeInterval(minute * 60))
                entries.append(DownloadsEntry(date: date, snapshot: snapshot.projected(to: date), isFresh: false))
            }
        }
        // Avec des téléchargements actifs, on demande un nouveau relevé rapidement
        // (le système décide en dernier ressort, selon le budget du widget).
        let next = now.addingTimeInterval(snapshot.active.isEmpty ? 30 * 60 : 5 * 60)
        return Timeline(entries: entries, policy: .after(next))
    }
}

/// Relevé direct des NAS depuis l'extension (sans l'app), avec un délai maximal.
enum LiveFetcher {
    static func fetch(timeout: TimeInterval = 8) async -> DownloadsSnapshot? {
        // Version non signée : pas d'accès au Trousseau de l'app, le widget s'en tient à l'instantané.
        guard !SharedEnvironment.handsOffToApp else { return nil }
        let settings = SharedEnvironment.loadSettings()
        guard !settings.nasList.isEmpty else { return nil }

        let blocked = Set(DownloadsSnapshot.read(from: SharedEnvironment.containerURL).nasStatus.filter(\.needsLogin).map(\.name))
        let results = await withTaskGroup(of: (Int, [DownloadTask]?, DownloadsSnapshot.NASStatus).self) { group in
            for (index, nas) in settings.nasList.enumerated() {
                group.addTask {
                    // NAS en attente d'une action dans l'app : pas de tentative (DSM bloque après trop d'échecs).
                    if blocked.contains(nas.name) {
                        return (index, nil, DownloadsSnapshot.NASStatus(name: nas.name, isReachable: false, message: "Connexion requise", needsLogin: true))
                    }
                    let connection = SharedEnvironment.headlessConnection(for: nas)
                    let tasks = await withTimeout(timeout) { try await connection.listTasks(interactive: false) }
                    let model = await withTimeout(3) { try await connection.systemInfo().model } ?? nil
                    await connection.release()
                    let status = DownloadsSnapshot.NASStatus(
                        name: nas.name,
                        model: model,
                        isReachable: tasks != nil,
                        message: tasks == nil ? "Injoignable" : nil
                    )
                    return (index, tasks, status)
                }
            }
            var collected: [(Int, [DownloadTask]?, DownloadsSnapshot.NASStatus)] = []
            for await result in group { collected.append(result) }
            return collected.sorted { $0.0 < $1.0 }
        }

        guard results.contains(where: { $0.1 != nil }) else { return nil }
        let entries = results.compactMap { result -> (nasName: String, tasks: [DownloadTask])? in
            guard let tasks = result.1 else { return nil }
            return (nasName: settings.nasList[result.0].name, tasks: tasks)
        }
        let snapshot = DownloadsSnapshot.make(from: entries, nasStatus: results.map(\.2))
        try? snapshot.write(to: SharedEnvironment.containerURL)
        return snapshot
    }

    private static func withTimeout<T: Sendable>(_ seconds: TimeInterval, _ operation: @escaping @Sendable () async throws -> T) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { try? await operation() }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
