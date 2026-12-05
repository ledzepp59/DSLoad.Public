import Foundation

/// Informations sur le NAS (`SYNO.DSM.Info`) : modèle (DS418play, DS1621+…), version de DSM, température.
public struct SystemInfo: Decodable, Equatable, Sendable {
    public var model: String?
    public var version: String?
    public var temperature: Int?
    public var uptime: Int?
    /// Numéro de série : identifie le NAS quelle que soit l'adresse utilisée.
    public var serial: String?

    enum CodingKeys: String, CodingKey {
        case serial
        case model
        case version = "version_string"
        case temperature
        case uptime
    }

    public init(model: String? = nil, version: String? = nil, temperature: Int? = nil, uptime: Int? = nil) {
        self.model = model
        self.version = version
        self.temperature = temperature
        self.uptime = uptime
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        temperature = try c.decodeIfPresent(FlexibleInt.self, forKey: .temperature).map { Int($0.value) }
        uptime = try c.decodeIfPresent(FlexibleInt.self, forKey: .uptime).map { Int($0.value) }
        serial = try? c.decodeIfPresent(String.self, forKey: .serial)
    }
}

public extension SynologyClient {
    func systemInfo() async throws -> SystemInfo {
        guard let descriptor = try await descriptor(for: SynologyAPI.dsmInfo),
              let version = descriptor.version(preferred: 1...2) else {
            throw SynologyError.apiUnavailable(SynologyAPI.dsmInfo)
        }
        let data = try await call(api: SynologyAPI.dsmInfo, version: version, method: "getinfo")
        return try JSONDecoder().decode(SystemInfo.self, from: data)
    }
}

public extension NASConnection {
    func systemInfo() async throws -> SystemInfo {
        try await connect().systemInfo()
    }
}
