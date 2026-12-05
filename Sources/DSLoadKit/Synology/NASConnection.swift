import Foundation

/// Fournit un code OTP quand DSM en réclame un (saisie par l'utilisateur).
/// Renvoyer `nil` annule la connexion.
public typealias OTPProvider = @Sendable (_ nas: NASConfiguration, _ previousAttemptFailed: Bool) async -> String?

/// Connexion de haut niveau à un NAS : choix automatique de l'adresse (locale puis distante),
/// ouverture de session avec OTP / jeton d'appareil, reconnexion transparente quand la session expire.
public actor NASConnection {
    public private(set) var configuration: NASConfiguration
    public private(set) var activeEndpoint: NASEndpoint?
    private var quickConnectEndpoints: [NASEndpoint]?
    private var quickConnectProblem: String?
    private var client: SynologyClient?
    /// Adresses qui ont mené à un autre NAS : écartées pour la suite de la session.
    private var foreignHosts: Set<String> = []
    let secrets: any SecretStore
    let deviceName: String
    private let transportFactory: @Sendable (NASConfiguration, NASEndpoint) -> any HTTPTransport
    private let otpProvider: OTPProvider
    private let now: @Sendable () -> Date

    public init(
        configuration: NASConfiguration,
        secrets: any SecretStore,
        deviceName: String,
        transportFactory: @escaping @Sendable (NASConfiguration, NASEndpoint) -> any HTTPTransport,
        otpProvider: @escaping OTPProvider,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.configuration = configuration
        self.secrets = secrets
        self.deviceName = deviceName
        self.transportFactory = transportFactory
        self.otpProvider = otpProvider
        self.now = now
    }

    public var isConnected: Bool { client != nil }

    func makeTransport(for endpoint: NASEndpoint) -> any HTTPTransport {
        transportFactory(configuration, endpoint)
    }

    /// Change la configuration (ex. nouvelle empreinte approuvée) et force une reconnexion.
    public func update(configuration: NASConfiguration) async {
        self.configuration = configuration
        await disconnect()
    }

    /// Ferme la session sur le NAS et oublie la session mémorisée.
    public func disconnect() async {
        await client?.logout()
        client = nil
        activeEndpoint = nil
        forgetSession()
    }

    /// Libère la connexion sans fermer la session DSM : la prochaine connexion (app, Safari,
    /// widget) la reprend directement, sans découverte ni identification.
    public func release() {
        client = nil
        activeEndpoint = nil
    }

    // MARK: Session mémorisée

    struct StoredSession: Codable {
        var endpoint: NASEndpoint
        var sid: String
        var descriptors: [String: APIDescriptor]
        var savedAt: Date
    }

    /// Une session mémorisée a échoué : ne pas la reprendre à la reconnexion suivante.
    private var skipStoredSession = false

    private func storedSession() -> StoredSession? {
        guard !skipStoredSession,
              let text = (try? secrets.string(for: .session(nas: configuration.id))) ?? nil,
              let session = try? JSONDecoder().decode(StoredSession.self, from: Data(text.utf8)),
              now().timeIntervalSince(session.savedAt) < 12 * 3600,
              session.endpoint.kind == .remote || NetworkPath.canReachLocalNetwork,
              !foreignHosts.contains(session.endpoint.host.lowercased()) else { return nil }
        return session
    }

    private func remember(_ client: SynologyClient) async {
        guard let endpoint = activeEndpoint, let sid = await client.sid, let descriptors = await client.knownDescriptors,
              let data = try? JSONEncoder().encode(StoredSession(endpoint: endpoint, sid: sid, descriptors: descriptors, savedAt: now())) else { return }
        try? secrets.set(String(decoding: data, as: UTF8.self), for: .session(nas: configuration.id))
    }

    private func forgetSession() {
        try? secrets.set(nil, for: .session(nas: configuration.id))
    }

    // MARK: Sélection de l'adresse

    private enum Probe {
        case found(Int, SynologyClient)
        case none([Int: Error])
    }

    /// Sonde toutes les adresses en parallèle et garde la première, dans l'ordre de préférence,
    /// qui répond à `SYNO.API.Info` — sans attendre les adresses moins prioritaires, plus lentes.
    /// Une erreur de certificat est remontée telle quelle pour que l'utilisateur puisse l'approuver.
    func resolveEndpoint() async throws -> SynologyClient {
        let all = await candidateEndpoints()
        var endpoints = all.filter { !foreignHosts.contains($0.host.lowercased()) }
        // En 4G/5G, les adresses du réseau local ne peuvent pas répondre : on ne les essaie pas.
        let remote = endpoints.filter { $0.kind == .remote && !NetworkDiagnosis.isLocal($0.host) }
        if !NetworkPath.canReachLocalNetwork {
            guard !remote.isEmpty else {
                throw SynologyError.endpointsFailed(["Hors Wi-Fi (4G/5G), seule une adresse distante peut répondre : renseignez « Accès distant » ou « QuickConnect » dans la fiche de ce NAS."])
            }
            endpoints = remote
        }
        guard !endpoints.isEmpty else {
            if let host = all.first?.host { throw SynologyError.wrongNAS(host: host, model: nil) }
            throw SynologyError.noReachableEndpoint
        }
        let configuration = self.configuration
        let factory = transportFactory

        let probe = await withTaskGroup(of: (Int, Result<SynologyClient, Error>).self) { group -> Probe in
            for (index, endpoint) in endpoints.enumerated() {
                group.addTask {
                    guard let url = endpoint.baseURL else { return (index, .failure(TransportError.unreachable("adresse invalide"))) }
                    let client = SynologyClient(
                        baseURL: url,
                        transport: factory(configuration, endpoint),
                        // Connexion et requêtes : DSM peut mettre plusieurs secondes à ouvrir une
                        // session (petits NAS, disques en veille). Seule la découverte est courte.
                        timeout: 25,
                        probeTimeout: endpoint.kind == .local ? 4 : 12
                    )
                    do {
                        try await client.discover()
                        return (index, .success(client))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            var results: [Int: Result<SynologyClient, Error>] = [:]
            for await (index, result) in group {
                results[index] = result
                // La meilleure adresse est connue dès que toutes les précédentes ont échoué.
                for candidate in endpoints.indices {
                    guard let known = results[candidate] else { break }
                    if case let .success(client) = known {
                        group.cancelAll()
                        return .found(candidate, client)
                    }
                }
            }
            return .none(results.compactMapValues { result in
                if case let .failure(error) = result { return error }
                return nil
            })
        }

        switch probe {
        case let .found(index, client):
            activeEndpoint = endpoints[index]
            return client
        case let .none(errors):
            for index in endpoints.indices {
                if let error = errors[index], case TransportError.untrustedCertificate = error { throw error }
            }
            // Les adresses QuickConnect ont pu changer (nouvelle IP publique, autre relais).
            quickConnectEndpoints = nil
            var details = endpoints.indices.map { index in
                let endpoint = endpoints[index]
                let cause = errors[index].map { NetworkDiagnosis.explain($0, endpoint: endpoint) } ?? "non essayée"
                return "\(endpoint.displayString) — \(cause)"
            }
            if let quickConnectProblem { details.append(quickConnectProblem) }
            throw SynologyError.endpointsFailed(details)
        }
    }

    /// Adresses saisies, complétées par celles de QuickConnect (adresses locales d'abord).
    func candidateEndpoints() async -> [NASEndpoint] {
        let configured = configuration.orderedEndpoints
        guard let id = configuration.quickConnectID?.trimmingCharacters(in: .whitespaces), !id.isEmpty else { return configured }
        if quickConnectEndpoints == nil {
            let service = NASEndpoint(kind: .remote, host: "global.quickconnect.to", port: 443)
            do {
                quickConnectEndpoints = try await QuickConnect.resolve(id: id, transport: transportFactory(configuration, service))
                quickConnectProblem = nil
            } catch {
                quickConnectProblem = "QuickConnect « \(id) » — aucune adresse obtenue auprès de Synology : "
                    + NetworkDiagnosis.explain(error, endpoint: service)
            }
        }
        let extra = (quickConnectEndpoints ?? []).filter { candidate in
            !configured.contains { $0.host.caseInsensitiveCompare(candidate.host) == .orderedSame && $0.port == candidate.port }
        }
        return configured.filter { $0.kind == .local } + extra.filter { $0.kind == .local }
            + configured.filter { $0.kind == .remote } + extra.filter { $0.kind == .remote }
    }

    // MARK: Session

    /// Ouvre une session si nécessaire. Le code OTP n'est demandé qu'à la première connexion :
    /// ensuite le jeton d'appareil (« did ») conservé dans le Trousseau suffit.
    /// Les appels simultanés partagent la même ouverture de session (un seul code demandé).
    /// - Parameter interactive: `false` pour les relevés automatiques : si un code est nécessaire,
    ///   l'erreur `otpRequired` est renvoyée au lieu d'interrompre l'utilisateur.
    @discardableResult
    public func connect(interactive: Bool = true) async throws -> SynologyClient {
        if let client { return client }
        if let pending = pendingLogin {
            do {
                return try await pending.task.value
            } catch SynologyError.otpRequired where interactive && !pending.interactive {
                // Le relevé automatique s'est arrêté faute de code : on le demande cette fois.
            }
            if let client { return client }
        }
        let task = Task { try await self.establish(interactive: interactive) }
        pendingLogin = (task, interactive)
        defer { if pendingLogin?.task == task { pendingLogin = nil } }
        let client = try await task.value
        self.client = client
        return client
    }

    private var pendingLogin: (task: Task<SynologyClient, Error>, interactive: Bool)?

    private func establish(interactive: Bool) async throws -> SynologyClient {
        // Reprise immédiate d'une session encore ouverte : aucun aller-retour avant la vraie requête.
        // Si elle a expiré, la première requête échoue et `withSession` se reconnecte normalement.
        if let stored = storedSession(), let url = stored.endpoint.baseURL {
            let client = SynologyClient(baseURL: url, transport: transportFactory(configuration, stored.endpoint),
                                        timeout: 25, probeTimeout: stored.endpoint.kind == .local ? 4 : 12)
            await client.restore(sid: stored.sid, descriptors: stored.descriptors)
            activeEndpoint = stored.endpoint
            return client
        }
        skipStoredSession = false
        let client = try await resolveEndpoint()
        try await login(client, interactive: interactive)
        await remember(client)
        return client
    }

    private func login(_ client: SynologyClient, interactive: Bool) async throws {
        let id = configuration.id
        guard let password = try secrets.string(for: .password(nas: id)), !password.isEmpty else {
            throw SynologyError.invalidCredentials
        }
        var deviceToken = try secrets.string(for: .deviceToken(nas: id))
        let host = configuration.name
        ActivityLog.shared.note(host, "jeton d'appareil", succeeded: deviceToken != nil,
                                deviceToken != nil ? "Jeton présent : DSLoad le présente à DSM (\(deviceName))."
                                                   : "Aucun jeton enregistré pour ce NAS sur cet appareil : DSM demandera un code.")
        var otp: String?
        var rejectedCodes = 0

        while true {
            do {
                let result = try await client.login(
                    account: configuration.account, password: password,
                    otpCode: otp, deviceToken: deviceToken, deviceName: deviceName
                )
                try await verifyIdentity(client)
                if let token = result.deviceToken, token != deviceToken {
                    do {
                        try secrets.set(token, for: .deviceToken(nas: id))
                        let reread = try secrets.string(for: .deviceToken(nas: id))
                        ActivityLog.shared.note(host, "jeton d'appareil", succeeded: reread == token,
                                                reread == token ? "Jeton reçu de DSM et enregistré dans le Trousseau."
                                                                : "Jeton enregistré mais illisible ensuite (Trousseau).")
                    } catch {
                        ActivityLog.shared.note(host, "jeton d'appareil", succeeded: false,
                                                "Jeton reçu mais NON enregistré : \(error)")
                        throw error
                    }
                } else if otp != nil, result.deviceToken == nil {
                    ActivityLog.shared.note(host, "jeton d'appareil", succeeded: false,
                                            "Code accepté, mais DSM n'a pas renvoyé de jeton d'appareil (« did »).")
                }
                return
            } catch SynologyError.otpRequired {
                // Jeton d'appareil absent ou révoqué : il faut un code.
                guard otp == nil else { throw SynologyError.otpInvalid }
                // Un relevé en arrière-plan (widget, extension) n'efface pas le jeton : un refus
                // ponctuel ne doit pas faire redemander le code à l'app.
                guard interactive || configuration.generatesOTP else { throw SynologyError.otpRequired }
                if deviceToken != nil {
                    // Le jeton n'est remplacé qu'après une connexion réussie au bon NAS : si
                    // l'adresse mène à un autre NAS, celui-ci refuse forcément notre jeton.
                    ActivityLog.shared.note(host, "jeton d'appareil", succeeded: false, "DSM refuse le jeton : un code est demandé.")
                    deviceToken = nil
                }
                otp = try await nextOTP(previousAttemptFailed: false, interactive: interactive)
            } catch SynologyError.otpInvalid {
                // Trois codes refusés : on s'arrête (DSM bloque l'adresse après trop d'échecs).
                rejectedCodes += 1
                guard rejectedCodes < 3 else { throw SynologyError.otpInvalid }
                otp = try await nextOTP(previousAttemptFailed: true, interactive: interactive)
            }
        }
    }

    /// Vérifie, par le numéro de série, que l'adresse mène bien à ce NAS. Le numéro est
    /// mémorisé à la première connexion par le réseau local. Une adresse qui mène ailleurs est
    /// écartée, sans enregistrer le jeton de l'autre NAS.
    private func verifyIdentity(_ client: SynologyClient) async throws {
        guard let serial = (try? await client.systemInfo())?.serial, !serial.isEmpty else { return }
        let key = SecretKey.serial(nas: configuration.id)
        let known = (try? secrets.string(for: key)) ?? nil
        if let known, !known.isEmpty {
            guard known != serial else { return }
            let host = client.baseURL.host ?? "?"
            let model = try? await client.systemInfo().model
            await client.logout()
            foreignHosts.insert(host.lowercased())
            ActivityLog.shared.note(configuration.name, "identité du NAS", succeeded: false,
                                    "\(host) répond avec le NAS n° \(serial)\(model.map { " (\($0))" } ?? "") au lieu du n° \(known) : adresse écartée.")
            throw SynologyError.wrongNAS(host: host, model: model)
        }
        if activeEndpoint?.kind == .local { try? secrets.set(serial, for: key) }
    }

    private func nextOTP(previousAttemptFailed: Bool, interactive: Bool) async throws -> String {
        if configuration.generatesOTP, !previousAttemptFailed,
           let seed = try secrets.string(for: .totpSecret(nas: configuration.id)),
           let generator = TOTP(base32OrURI: seed) {
            return generator.code(at: now())
        }
        guard interactive else { throw SynologyError.otpRequired }
        guard let code = await otpProvider(configuration, previousAttemptFailed) else { throw CancellationError() }
        return code.filter(\.isNumber)
    }

    /// Oublie la session si c'est bien celle qui a échoué (un autre appel a pu en ouvrir une neuve).
    private func invalidate(_ failed: SynologyClient) {
        guard client === failed else { return }
        client = nil
        activeEndpoint = nil
        skipStoredSession = true
        forgetSession()
    }

    /// Exécute une opération ; si la session a expiré, se reconnecte une fois et recommence.
    /// - Parameters:
    ///   - interactive: voir `connect(interactive:)`.
    ///   - idempotent: l'opération peut être rejouée sans risque après une erreur réseau
    ///     (lister, mettre en pause…). Une création de tâche ne l'est pas : après un délai dépassé,
    ///     le NAS a pu la recevoir, et la rejouer créerait un doublon.
    public func withSession<T: Sendable>(
        interactive: Bool = true,
        idempotent: Bool = true,
        _ body: @Sendable (DownloadStationService) async throws -> T
    ) async throws -> T {
        let client = try await connect(interactive: interactive)
        do {
            return try await body(DownloadStationService(client: client))
        } catch SynologyError.sessionExpired {
            invalidate(client)
            let fresh = try await connect(interactive: interactive)
            return try await body(DownloadStationService(client: fresh))
        } catch let error as TransportError {
            // Changement de réseau (ex. Mac sorti de la maison) : on rebascule d'adresse.
            invalidate(client)
            guard idempotent || Self.requestNeverReachedServer(error) else { throw error }
            let fresh = try await connect(interactive: interactive)
            return try await body(DownloadStationService(client: fresh))
        }
    }

    private static func requestNeverReachedServer(_ error: TransportError) -> Bool {
        switch error {
        case .unreachable, .untrustedCertificate: true
        case .timedOut, .httpStatus: false
        }
    }

    // MARK: Raccourcis

    public func listTasks(interactive: Bool = true) async throws -> [DownloadTask] {
        try await withSession(interactive: interactive) { try await $0.listTasks() }
    }

    public func add(urls: [String], destination: String? = nil, interactive: Bool = true) async throws {
        let destination = destination ?? configuration.defaultDestination
        try await withSession(interactive: interactive, idempotent: false) {
            try await $0.createTasks(urls: urls, destination: destination)
        }
    }

    public func perform(_ action: DownloadStationService.Action, ids: [String], interactive: Bool = true) async throws {
        try await withSession(interactive: interactive) { try await $0.perform(action, ids: ids) }
    }
}
