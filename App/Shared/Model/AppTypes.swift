import DSLoadKit
import Foundation

enum SidebarItem: Hashable {
    case all
    case nas(UUID)
    case usage
}

enum TaskFilter: String, CaseIterable, Identifiable {
    case all, active, completed, failed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "Toutes"
        case .active: "En cours"
        case .completed: "Terminées"
        case .failed: "Erreurs"
        }
    }

    var systemImage: String {
        switch self {
        case .all: "tray.full"
        case .active: "arrow.down.circle"
        case .completed: "checkmark.circle"
        case .failed: "exclamationmark.triangle"
        }
    }

    func includes(_ task: DownloadTask) -> Bool {
        switch self {
        case .all: true
        case .active: task.status.isActive || task.status == .paused
        case .completed: task.status.isComplete
        case .failed: task.status == .error || task.status == .captchaNeeded
        }
    }
}

/// État d'un NAS dans l'interface.
struct NASState: Equatable {
    enum Phase: Equatable {
        case idle
        case connecting
        case connected(NASEndpoint.Kind)
        case needsLogin
        case untrustedCertificate(host: String, sha256: String)
        case failed(String)
    }

    var phase: Phase = .idle
    var tasks: [DownloadTask] = []
    var lastUpdate: Date?
    var nextRetry: Date?
    /// Modèle (DS418play, DS1621+…), version de DSM, température.
    var info: SystemInfo?
    var lastInfoUpdate: Date?

    var isConnected: Bool {
        if case .connected = phase { return true }
        return false
    }
}

/// Une tâche avec le NAS qui la porte (la vue « Tous les NAS » mélange plusieurs NAS).
struct TaskItem: Identifiable, Hashable {
    var nasID: UUID
    var nasName: String
    var task: DownloadTask

    var id: String { "\(nasID.uuidString)/\(task.id)" }
}

struct OTPRequest: Identifiable, Equatable {
    let id = UUID()
    let nas: NASConfiguration
    let previousAttemptFailed: Bool
}

struct Toast: Identifiable, Equatable {
    enum Style: Equatable { case success, info, error }

    let id = UUID()
    var message: String
    var style: Style

    var systemImage: String {
        switch style {
        case .success: "checkmark.circle.fill"
        case .info: "info.circle.fill"
        case .error: "exclamationmark.triangle.fill"
        }
    }
}

/// Liens en attente de confirmation dans la fenêtre d'ajout.
struct ComposerDraft: Identifiable, Equatable {
    let id = UUID()
    var text: String
    var nasID: UUID?
    var destination: String?
    var pageTitle: String?
}

extension DownloadTask {
    /// Symbole SF selon le type de fichier.
    var symbolName: String {
        let ext = (title as NSString).pathExtension.lowercased()
        switch ext {
        case "mkv", "mp4", "avi", "m4v", "mov", "wmv", "ts", "webm": return "film"
        case "mp3", "flac", "m4a", "aac", "wav", "ogg", "opus": return "music.note"
        case "zip", "rar", "7z", "tar", "gz", "bz2", "xz", "tgz": return "doc.zipper"
        case "iso", "dmg", "img": return "opticaldiscdrive"
        case "pdf", "epub", "mobi", "cbz", "cbr": return "book.closed"
        case "jpg", "jpeg", "png", "heic", "gif", "webp": return "photo"
        case "exe", "pkg", "msi", "app", "apk", "ipa": return "app.badge"
        case "srt", "ass", "sub", "vtt": return "captions.bubble"
        default:
            if ext.hasPrefix("r"), ext.dropFirst().allSatisfy(\.isNumber), !ext.dropFirst().isEmpty { return "doc.zipper" }
            if ext.range(of: #"^\d{3}$"#, options: .regularExpression) != nil { return "doc.zipper" }
            return "doc"
        }
    }

    /// Ordre d'affichage : téléchargements en cours, puis en attente, en pause, erreurs, terminés.
    var sortRank: Int {
        switch status {
        case .downloading, .finishing, .extracting, .hashChecking: 0
        case .waiting, .fileHostingWaiting, .preprocessing: 1
        case .captchaNeeded, .error: 2
        case .paused: 3
        case .unknown: 4
        case .finished, .seeding: 5
        }
    }
}
