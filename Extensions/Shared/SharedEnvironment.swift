import DSLoadKit
import Foundation
import Security
#if canImport(UIKit)
import UIKit
#endif
#if os(macOS)
import AppKit
#endif

/// Ce que l'app et ses extensions partagent : conteneur App Group (réglages, boîte de
/// réception, instantané des widgets) et Trousseau.
/// Ce fichier est compilé dans l'app ET dans chaque extension.
enum SharedEnvironment {
    static var appGroupIdentifier: String {
        Bundle.main.object(forInfoDictionaryKey: "DSLoadAppGroup") as? String ?? "group.\(identifier)"
    }

    /// Identifiant de l'app (DSLOAD_BUNDLE_ID), le même dans l'app et ses extensions :
    /// nom du service dans le Trousseau, type du widget, tâche de fond.
    static var identifier: String {
        Bundle.main.object(forInfoDictionaryKey: "DSLoadIdentifier") as? String ?? "DSLoad"
    }

    static var keychainGroup: String? {
        Bundle.main.object(forInfoDictionaryKey: "DSLoadKeychainGroup") as? String
    }

    /// Conteneur partagé ; à défaut (entitlement absent, ex. compilation non signée),
    /// le dossier Application Support de l'app.
    static var containerURL: URL {
        if hasAppGroupEntitlement,
           let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) {
            return url
        }
        #if os(macOS)
        // Dossier réel de l'utilisateur, et non celui du conteneur isolé d'une extension :
        // le widget de la version non signée y lit l'instantané écrit par l'app.
        if let home = getpwuid(getuid())?.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: home), isDirectory: true)
                .appendingPathComponent("Library/Application Support/DSLoad", isDirectory: true)
        }
        #endif
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("DSLoad", isDirectory: true)
    }

    /// L'app est-elle signée avec l'App Group ? Sans compte développeur (app non signée),
    /// on n'utilise pas le conteneur partagé : macOS afficherait une alerte de confidentialité.
    static var hasAppGroupEntitlement: Bool {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil),
              let value = SecTaskCopyValueForEntitlement(task, "com.apple.security.application-groups" as CFString, nil),
              let groups = value as? [String] else { return false }
        return groups.contains(appGroupIdentifier)
        #else
        return true
        #endif
    }

    /// Extension compilée sans compte développeur (pas d'App Group) : elle ne voit ni les
    /// réglages ni le Trousseau de l'app, et lui transmet donc les liens par `dsload://add`.
    static var handsOffToApp: Bool {
        #if os(macOS)
        Bundle.main.bundleURL.pathExtension == "appex" && !hasAppGroupEntitlement
        #else
        false
        #endif
    }

    /// Ouvre DSLoad avec ces liens (fenêtre d'ajout, ou envoi immédiat selon ses réglages).
    @discardableResult
    static func handOff(_ links: [URL]) -> Bool {
        #if os(macOS)
        guard let url = IncomingRequest.addURL(for: links) else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open(url, configuration: configuration)
        return true
        #else
        return false
        #endif
    }

    /// Dossier de la version non signée (`~/Library/Application Support/DSLoad`).
    static var legacyContainerURL: URL? {
        #if os(macOS)
        guard let home = getpwuid(getuid())?.pointee.pw_dir else { return nil }
        return URL(fileURLWithPath: String(cString: home), isDirectory: true)
            .appendingPathComponent("Library/Application Support/DSLoad", isDirectory: true)
        #else
        return nil
        #endif
    }

    /// Première ouverture de la version signée : reprend les réglages et l'historique de la
    /// version non signée (le dossier partagé est alors encore vide).
    static func importLegacyFiles() {
        guard hasAppGroupEntitlement, let legacy = legacyContainerURL, legacy != containerURL else { return }
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: containerURL, withIntermediateDirectories: true)
        // Réglages : repris tant que la version signée n'a aucun NAS (fichier absent ou vide).
        let legacySettings = AppSettings.load(from: legacy.appendingPathComponent("settings.json"))
        if !legacySettings.nasList.isEmpty, loadSettings().nasList.isEmpty {
            try? saveSettings(legacySettings)
        }
        let source = legacy.appendingPathComponent(UsageLedger.fileName)
        let target = containerURL.appendingPathComponent(UsageLedger.fileName)
        if !fileManager.fileExists(atPath: target.path), fileManager.fileExists(atPath: source.path) {
            try? fileManager.copyItem(at: source, to: target)
        }
    }

    static var settingsURL: URL { containerURL.appendingPathComponent("settings.json") }

    static var inbox: SharedInbox { SharedInbox(directory: containerURL.appendingPathComponent("Inbox", isDirectory: true)) }

    /// Trousseau partagé app + extensions ; synchronisé via iCloud si l'option est active.
    static var secrets: any SecretStore { secrets(synchronized: loadSettings().iCloudSync) }

    static func secrets(synchronized: Bool) -> KeychainSecretStore {
        KeychainSecretStore(service: identifier, accessGroup: keychainGroup, synchronizes: synchronized)
    }

    /// Enregistre les réglages. Un fichier déposé par un autre programme (copie depuis le
    /// Terminal…) peut refuser d'être remplacé : on le supprime alors avant de réécrire.
    static func saveSettings(_ settings: AppSettings) throws {
        do {
            try settings.save(to: settingsURL)
        } catch {
            guard FileManager.default.fileExists(atPath: settingsURL.path) else { throw error }
            try? FileManager.default.removeItem(at: settingsURL)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(settings)
            guard FileManager.default.createFile(atPath: settingsURL.path, contents: data) else { throw error }
        }
    }

    static func loadSettings() -> AppSettings { AppSettings.load(from: settingsURL) }

    /// Nom présenté à DSM pour le jeton d'appareil (visible dans DSM → Personnel → Sécurité).
    static var deviceName: String {
        #if os(macOS)
        let name = Host.current().localizedName ?? "Mac"
        return "DSLoad (\(name))"
        #else
        // DSM associe le jeton d'appareil à ce nom : il doit rester identique d'un lancement à
        // l'autre et entre l'app et ses extensions (le nom réseau de l'iPhone, lui, varie).
        let defaults = UserDefaults(suiteName: appGroupIdentifier) ?? .standard
        if let stored = defaults.string(forKey: "deviceName") { return stored }
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let model = machine.hasPrefix("iPad") ? "iPad" : "iPhone"
        let name = "DSLoad (\(model) \(UUID().uuidString.prefix(4)))"
        defaults.set(name, forKey: "deviceName")
        return name
        #endif
    }

    static func transport(for configuration: NASConfiguration) -> any HTTPTransport {
        URLSessionTransport(pinnedSHA256: configuration.trustedCertificateSHA256)
    }

    /// Connexion non interactive (extensions, raccourcis) : si un code OTP est nécessaire
    /// et ne peut pas être généré, l'envoi échoue et les liens passent par la boîte de réception.
    static func headlessConnection(for configuration: NASConfiguration) -> NASConnection {
        NASConnection(
            configuration: configuration,
            secrets: secrets,
            deviceName: deviceName,
            transportFactory: { configuration, _ in transport(for: configuration) },
            otpProvider: { _, _ in nil }
        )
    }
}
