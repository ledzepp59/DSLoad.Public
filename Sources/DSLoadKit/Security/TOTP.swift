import Foundation

/// Générateur de codes à usage unique (RFC 6238, HMAC-SHA1, 6 chiffres, pas de 30 s),
/// compatible avec la double authentification de DSM.
public struct TOTP: Sendable {
    public let secret: [UInt8]
    public var digits: Int = 6
    public var period: TimeInterval = 30

    public init(secret: [UInt8], digits: Int = 6, period: TimeInterval = 30) {
        self.secret = secret
        self.digits = digits
        self.period = period
    }

    /// Accepte la clé Base32 affichée par DSM (« clé secrète ») ou une URI `otpauth://`.
    public init?(base32OrURI input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var secretString = trimmed
        if trimmed.lowercased().hasPrefix("otpauth://"),
           let components = URLComponents(string: trimmed),
           let value = components.queryItems?.first(where: { $0.name.lowercased() == "secret" })?.value {
            secretString = value
        }
        guard let bytes = Base32.decode(secretString), !bytes.isEmpty else { return nil }
        self.init(secret: bytes)
    }

    public func code(at date: Date = Date()) -> String {
        code(counter: UInt64(max(0, date.timeIntervalSince1970) / period))
    }

    public func code(counter: UInt64) -> String {
        let message = (0..<8).map { UInt8(truncatingIfNeeded: counter >> UInt64(56 - $0 * 8)) }
        let mac = SHA1.hmac(key: secret, message: message)
        let offset = Int(mac[mac.count - 1] & 0x0f)
        let binary = (UInt32(mac[offset] & 0x7f) << 24)
            | (UInt32(mac[offset + 1]) << 16)
            | (UInt32(mac[offset + 2]) << 8)
            | UInt32(mac[offset + 3])
        var modulo: UInt32 = 1
        for _ in 0..<digits { modulo *= 10 }
        let value = String(binary % modulo)
        return String(repeating: "0", count: max(0, digits - value.count)) + value
    }

    /// Secondes restantes avant le changement de code.
    public func secondsRemaining(at date: Date = Date()) -> Int {
        let elapsed = date.timeIntervalSince1970.truncatingRemainder(dividingBy: period)
        return Int(period - elapsed)
    }
}

public enum Base32 {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    public static func decode(_ string: String) -> [UInt8]? {
        var buffer: UInt32 = 0
        var bits = 0
        var output: [UInt8] = []
        for character in string.uppercased() {
            if character == "=" || character == " " || character == "-" { continue }
            guard let index = alphabet.firstIndex(of: character) else { return nil }
            buffer = (buffer << 5) | UInt32(index)
            bits += 5
            if bits >= 8 {
                bits -= 8
                output.append(UInt8(truncatingIfNeeded: buffer >> UInt32(bits)))
            }
        }
        return output
    }
}
