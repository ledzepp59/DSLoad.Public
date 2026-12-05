import Foundation

public enum CertificateFingerprint {
    /// Normalise une empreinte (`AB:CD:…`, espaces, majuscules) en hexadécimal minuscule continu.
    public static func normalize(_ fingerprint: String) -> String {
        fingerprint.lowercased().filter { $0.isHexDigit }
    }

    /// Présentation lisible : `ab:cd:ef:…`.
    public static func display(_ fingerprint: String) -> String {
        let hex = Array(normalize(fingerprint))
        return stride(from: 0, to: hex.count, by: 2)
            .map { String(hex[$0..<min($0 + 2, hex.count)]) }
            .joined(separator: ":")
    }
}
