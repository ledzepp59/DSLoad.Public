import Foundation

/// Lecture d'un nom de release (« Backrooms.2026.MULTI.VF2.2160p.HEVC-HYPERION.mkv ») :
/// titre, année, épisode. Sert à repérer qu'un film est déjà sur le NAS, même dans une autre
/// version (1080p au lieu de 2160p, autre équipe…).
public struct ReleaseName: Equatable, Sendable {
    public var title: String
    public var year: Int?
    /// « s01e03 », ou « s01 » pour une saison complète.
    public var episode: String?

    /// Clé de comparaison : « backrooms 2026 », « the office s01e03 ».
    public var key: String {
        [title, year.map(String.init), episode].compactMap { $0 }.joined(separator: " ")
    }

    public init?(_ fileName: String) {
        let base = Self.stripExtensions(fileName).lowercased()
        let separators = CharacterSet(charactersIn: " ._-+[](){}")
        let tokens = base.components(separatedBy: separators).filter { !$0.isEmpty }
        var titleTokens: [String] = []
        var year: Int?
        var episode: String?

        for (index, token) in tokens.enumerated() {
            if index > 0, let value = Int(token), token.count == 4, (1920...2099).contains(value) {
                year = value
                if let next = tokens.dropFirst(index + 1).first, let found = Self.episode(in: next) { episode = found }
                break
            }
            if let found = Self.episode(in: token) {
                episode = found
                break
            }
            if Self.isResolution(token) || index > 0 && Self.markers.contains(token) { break }
            titleTokens.append(token)
        }
        let title = titleTokens.map(Self.foldDiacritics).joined(separator: " ")
        // Un titre d'une seule lettre ou purement numérique ne permet pas de comparer sans fausses alertes.
        guard title.count >= 2, title.contains(where: \.isLetter) || year != nil else { return nil }
        self.title = title
        self.year = year
        self.episode = episode
    }

    /// Nom sans extension(s), normalisé, pour repérer le même fichier exact.
    public static func normalizedFileName(_ name: String) -> String {
        stripExtensions(name).lowercased().map { $0.isLetter || $0.isNumber ? $0 : " " }
            .reduce(into: "") { $0.append($1) }
            .split(separator: " ").joined(separator: " ")
    }

    static func stripExtensions(_ name: String) -> String {
        var result = name
        // « Album.zip.html », « Film.part1.rar », « Film.mkv »
        for _ in 0..<3 {
            let ext = (result as NSString).pathExtension.lowercased()
            guard !ext.isEmpty, ext.count <= 5, ext.allSatisfy({ $0.isLetter || $0.isNumber }),
                  knownExtensions.contains(ext) || ext.hasPrefix("part") || ext.allSatisfy(\.isNumber) && ext.count == 3 else { break }
            result = (result as NSString).deletingPathExtension
        }
        return result
    }

    private static func episode(in token: String) -> String? {
        // s01e03, s01, 1x03
        let chars = Array(token)
        if chars.first == "s", chars.count >= 2 {
            let rest = String(chars.dropFirst())
            let parts = rest.split(separator: "e", maxSplits: 1, omittingEmptySubsequences: false)
            if let season = Int(parts[0]), parts[0].count <= 2 {
                if parts.count == 2, let number = Int(parts[1].prefix { $0.isNumber }), !parts[1].isEmpty {
                    return String(format: "s%02de%02d", season, number)
                }
                if parts.count == 1 { return String(format: "s%02d", season) }
            }
        }
        let cross = token.split(separator: "x")
        if cross.count == 2, let season = Int(cross[0]), let number = Int(cross[1]), cross[0].count <= 2, cross[1].count == 2 {
            return String(format: "s%02de%02d", season, number)
        }
        return nil
    }

    private static func isResolution(_ token: String) -> Bool {
        token.hasSuffix("p") && Int(token.dropLast()) != nil || token == "4k" || token == "8k"
    }

    private static func foldDiacritics(_ token: String) -> String {
        token.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }

    private static let knownExtensions: Set<String> = [
        "mkv", "mp4", "avi", "m4v", "mov", "ts", "wmv", "iso", "zip", "rar", "7z", "tar", "gz",
        "html", "htm", "flac", "mp3", "m4a", "srt", "nfo", "torrent", "epub", "pdf", "cbz", "cbr",
    ]

    private static let markers: Set<String> = [
        "multi", "multi2", "french", "truefrench", "vff", "vfq", "vfi", "vf", "vf2", "vo", "vostfr", "subfrench",
        "web", "webrip", "webdl", "dl", "bluray", "bdrip", "brrip", "dvdrip", "hdtv", "hdrip", "remux", "uhd",
        "hdr", "hdr10", "dv", "x264", "x265", "h264", "h265", "hevc", "avc", "av1", "10bit", "proper", "repack",
        "extended", "integrale", "complete", "custom", "imax",
    ]
}

/// Un fichier ou une tâche déjà présent qui ressemble au fichier qu'on s'apprête à envoyer.
public struct DuplicateMatch: Hashable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable {
        /// Même nom de fichier.
        case identical
        /// Même film / épisode, dans une autre version.
        case otherVersion
    }

    public enum Location: Hashable, Sendable {
        /// Tâche Download Station (en cours, en pause, terminée…).
        case task(status: DownloadTask.Status)
        /// Fichier déjà présent sur le NAS.
        case file(path: String)
    }

    public var kind: Kind
    public var nasName: String
    public var name: String
    public var location: Location
    public var size: Int64?

    public var id: String { "\(nasName)|\(name)|\(location)" }

    public init(kind: Kind, nasName: String, name: String, location: Location, size: Int64? = nil) {
        self.kind = kind
        self.nasName = nasName
        self.name = name
        self.location = location
        self.size = size
    }

    /// Le lien ne mérite pas d'être renvoyé (même fichier déjà là, ou en cours).
    public var isBlocking: Bool {
        if kind == .identical { return true }
        if case let .task(status) = location, status.isActive || status == .paused { return true }
        return false
    }

    public var summary: String {
        let what = kind == .identical ? "Déjà" : "Autre version"
        switch location {
        case let .task(status) where status.isComplete:
            return "\(what) téléchargé sur \(nasName)"
        case let .task(status):
            return "\(what) dans Download Station sur \(nasName) (\(status.localizedName.lowercased()))"
        case let .file(path):
            return "\(what) sur \(nasName) : \(path)"
        }
    }
}

public enum DuplicateFinder {
    /// Compare un nom de fichier à des candidats (tâches, fichiers) et renvoie les ressemblances,
    /// identiques d'abord.
    public static func matches(
        for fileName: String,
        among candidates: [(nasName: String, name: String, location: DuplicateMatch.Location, size: Int64?)]
    ) -> [DuplicateMatch] {
        let exact = ReleaseName.normalizedFileName(fileName)
        let key = ReleaseName(fileName)?.key
        var result: [DuplicateMatch] = []
        for candidate in candidates {
            let kind: DuplicateMatch.Kind
            if !exact.isEmpty, ReleaseName.normalizedFileName(candidate.name) == exact {
                kind = .identical
            } else if let key, ReleaseName(candidate.name)?.key == key {
                kind = .otherVersion
            } else {
                continue
            }
            let match = DuplicateMatch(kind: kind, nasName: candidate.nasName, name: candidate.name, location: candidate.location, size: candidate.size)
            if !result.contains(match) { result.append(match) }
        }
        return result.sorted { ($0.kind == .identical ? 0 : 1) < ($1.kind == .identical ? 0 : 1) }
    }

    /// Mot le plus distinctif du titre, pour la recherche File Station (qui compare des sous-chaînes).
    public static func searchPattern(for fileName: String) -> String? {
        guard let release = ReleaseName(fileName) else { return nil }
        let words = release.title.split(separator: " ").map(String.init).filter { $0.count >= 3 && !stopWords.contains($0) }
        return words.max { $0.count < $1.count } ?? release.title.split(separator: " ").first.map(String.init)
    }

    private static let stopWords: Set<String> = ["the", "and", "les", "des", "une", "pour", "dans", "avec", "aux"]
}
