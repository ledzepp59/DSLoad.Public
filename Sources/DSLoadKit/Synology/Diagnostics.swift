import Foundation

/// Résultat d'un diagnostic de connexion, présenté ligne par ligne dans les réglages.
public struct DiagnosticStep: Identifiable, Equatable, Sendable {
    public enum Outcome: Equatable, Sendable { case success, warning, failure, skipped }

    public var id: Int
    public var title: String
    public var detail: String
    public var outcome: Outcome

    public init(id: Int, title: String, detail: String, outcome: Outcome) {
        self.id = id
        self.title = title
        self.detail = detail
        self.outcome = outcome
    }
}

public extension NASConnection {
    /// Teste chaque adresse, la découverte des API, l'ouverture de session et Download Station.
    /// Ne demande jamais de code OTP (le diagnostic doit rester non interactif).
    func diagnose(now: @escaping @Sendable () -> Date = Date.init) async -> [DiagnosticStep] {
        var steps: [DiagnosticStep] = []
        func add(_ title: String, _ detail: String, _ outcome: DiagnosticStep.Outcome) {
            steps.append(DiagnosticStep(id: steps.count, title: title, detail: detail, outcome: outcome))
        }

        let configuration = self.configuration
        var reachable: SynologyClient?

        let candidates = await candidateEndpoints()
        if let id = configuration.quickConnectID, !id.isEmpty {
            let found = candidates.count - configuration.endpoints.count
            add("QuickConnect", found > 0 ? "« \(id) » : \(found) adresse(s) supplémentaire(s) obtenue(s) auprès de Synology"
                : "« \(id) » : aucune adresse obtenue (identifiant inconnu ou QuickConnect désactivé dans DSM)",
                found > 0 ? .success : .warning)
        }

        for endpoint in candidates {
            let label = endpoint.kind == .local ? "Adresse locale" : "Accès distant"
            guard let url = endpoint.baseURL else {
                add(label, "\(endpoint.host) : adresse invalide", .failure)
                continue
            }
            let client = SynologyClient(baseURL: url, transport: makeTransport(for: endpoint), timeout: 25, probeTimeout: endpoint.kind == .local ? 4 : 10)
            let start = now()
            do {
                let apis = try await client.discover()
                let milliseconds = Int(now().timeIntervalSince(start) * 1000)
                add(label, "\(endpoint.displayString) répond (\(milliseconds) ms)", .success)
                if reachable == nil {
                    reachable = client
                    let ds = apis[SynologyAPI.downloadStation2Task] != nil ? "Download Station (DSM 7)"
                        : apis[SynologyAPI.downloadStationTask] != nil ? "Download Station (API v1)" : nil
                    add("Download Station", ds.map { "\($0) disponible" } ?? "Paquet Download Station introuvable sur ce NAS", ds == nil ? .failure : .success)
                    let fileStation = apis[SynologyAPI.fileStationList] != nil && apis[SynologyAPI.fileStationExtract] != nil
                    add("File Station", fileStation ? "Dossiers, extraction et rangement disponibles" : "Indisponible : choix des dossiers, extraction et rangement désactivés",
                        fileStation ? .success : .warning)
                }
            } catch let TransportError.untrustedCertificate(host, sha256) {
                add(label, "\(host) : certificat auto-signé non approuvé (\(CertificateFingerprint.display(sha256).prefix(23))…)", .warning)
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                add(label, "\(endpoint.displayString) : \(message)", .failure)
            }
        }

        guard let client = reachable else {
            add("Connexion", "Aucune adresse ne répond : vérifiez l'adresse, le port (5000/5001) et le réseau.", .failure)
            return steps
        }

        do {
            guard let password = try secrets.string(for: .password(nas: configuration.id)), !password.isEmpty else {
                add("Compte", "Aucun mot de passe enregistré pour \(configuration.account).", .failure)
                return steps
            }
            let token = try secrets.string(for: .deviceToken(nas: configuration.id))
            var otp: String?
            if configuration.generatesOTP, let seed = try secrets.string(for: .totpSecret(nas: configuration.id)) {
                otp = TOTP(base32OrURI: seed)?.code(at: now())
            }
            _ = try await client.login(account: configuration.account, password: password, otpCode: token == nil ? otp : nil,
                                       deviceToken: token, deviceName: deviceName)
            add("Compte", token != nil ? "Session ouverte avec le jeton d'appareil (pas de code OTP nécessaire)." : "Session ouverte.", .success)
        } catch SynologyError.otpRequired {
            add("Compte", "Mot de passe accepté ; un code OTP sera demandé à la prochaine connexion.", .warning)
            return steps
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            add("Compte", message, .failure)
            return steps
        }

        do {
            let tasks = try await DownloadStationService(client: client).listTasks()
            let active = tasks.filter { $0.status.isActive }.count
            add("Tâches", "\(tasks.count) tâche(s) dans Download Station, dont \(active) en cours.", .success)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            add("Tâches", message, .failure)
        }
        if let info = try? await client.systemInfo() {
            let parts = [info.model, info.version, info.temperature.map { "\($0) °C" }].compactMap { $0 }
            add("NAS", parts.joined(separator: " · "), .success)
        }
        await client.logout()
        return steps
    }
}
