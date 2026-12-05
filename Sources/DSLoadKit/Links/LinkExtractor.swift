import Foundation

/// Extrait des liens téléchargeables d'un texte libre (presse-papiers, glisser-déposer, page web).
public enum LinkExtractor {
    public static let supportedSchemes: Set<String> = ["http", "https", "ftp", "ftps", "magnet", "ed2k", "thunder", "flashget", "qqdl"]

    /// Domaines 1fichier (le service utilise plusieurs alias).
    public static let oneFichierHosts: Set<String> = [
        "1fichier.com", "alterupload.com", "cjoint.net", "desfichiers.com", "dfichiers.com",
        "megadl.fr", "mesfichiers.org", "piecejointe.net", "pjointe.com", "tenvoi.com", "dl4free.com",
    ]

    /// Renvoie les liens dans l'ordre d'apparition, sans doublons.
    public static func links(in text: String) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "<>\"'`|"))
        for token in text.components(separatedBy: separators) {
            guard let url = normalizedURL(from: token) else { continue }
            let key = url.absoluteString
            if seen.insert(key).inserted { result.append(url) }
        }
        return result
    }

    static func normalizedURL(from rawToken: String) -> URL? {
        var token = rawToken.trimmingCharacters(in: CharacterSet(charactersIn: "()[]{},;"))
        while let last = token.last, ".,;:!?)".contains(last) { token.removeLast() }
        guard let schemeEnd = token.firstIndex(of: ":") else { return nil }
        let scheme = token[..<schemeEnd].lowercased()
        guard supportedSchemes.contains(scheme) else { return nil }
        if scheme == "magnet" || scheme == "ed2k" || scheme == "thunder" || scheme == "flashget" || scheme == "qqdl" {
            return URL(string: token)
        }
        guard let url = URL(string: token) ?? URL(string: token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""),
              let host = url.host, host.contains(".") else { return nil }
        return isOneFichier(url) ? cleanOneFichier(url) : url
    }

    public static func isOneFichier(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return oneFichierHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Autres hébergeurs de fichiers (mêmes listes que l'extension Safari).
    public static let fileHosts: Set<String> = [
        "uptobox.com", "rapidgator.net", "turbobit.net", "nitroflare.com", "mega.nz", "mediafire.com",
        "gofile.io", "pixeldrain.com", "filefactory.com", "ddownload.com", "katfile.com", "uploaded.net",
        "uloz.to", "dropbox.com", "drive.google.com", "wetransfer.com", "send.cm", "krakenfiles.com",
    ]

    static let downloadExtensions: Set<String> = [
        "zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "iso", "img", "dmg", "pkg", "exe", "msi", "apk", "ipa",
        "mkv", "mp4", "avi", "m4v", "mov", "wmv", "webm", "ts", "mp3", "flac", "m4a", "aac", "wav", "ogg",
        "epub", "mobi", "pdf", "cbz", "cbr", "torrent", "srt", "bin", "deb", "rpm", "appimage",
    ]

    /// Lien probablement téléchargeable (et non une simple page web) : 1fichier et autres
    /// hébergeurs, magnet, ed2k, FTP, ou lien direct vers une archive, une vidéo, une image disque…
    public static func isLikelyDownload(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased() ?? ""
        if ["magnet", "ed2k", "ftp", "ftps", "thunder", "flashget", "qqdl"].contains(scheme) { return true }
        if isOneFichier(url) { return true }
        if let host = url.host?.lowercased(), fileHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return true }
        let ext = url.pathExtension.lowercased()
        if downloadExtensions.contains(ext) { return true }
        // Archives en plusieurs parties : .r00, .001…
        return ext.count == 3 && (ext.hasPrefix("r") && Int(ext.dropFirst()) != nil || Int(ext) != nil)
    }

    /// `https://1fichier.com/?abc123&af=42` → `https://1fichier.com/?abc123`
    /// (supprime les paramètres d'affiliation qui gênent certains modules d'hébergeur).
    static func cleanOneFichier(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let query = components.percentEncodedQuery else { return url }
        let parts = query.split(separator: "&")
        guard let identifier = parts.first(where: { !$0.contains("=") }) else { return url }
        components.percentEncodedQuery = String(identifier)
        components.fragment = nil
        return components.url ?? url
    }
}
