import DSLoadKit
import Foundation

/// Synchronise les réglages (liste des NAS, adresses, règles, options — aucun secret) entre
/// les appareils de l'utilisateur, via le stockage clé-valeur d'iCloud.
/// Les identifiants, eux, passent par le Trousseau iCloud (`KeychainSecretStore`).
@MainActor
final class CloudSettingsSync {
    private static let key = "settings.v1"
    private static let localModifiedKey = "settingsModifiedAt"

    private let store = NSUbiquitousKeyValueStore.default
    private var observer: NSObjectProtocol?
    private var onRemoteChange: ((AppSettings) -> Void)?

    /// Date de la dernière modification locale des réglages.
    var localModifiedAt: Date? {
        get { UserDefaults.standard.object(forKey: Self.localModifiedKey) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: Self.localModifiedKey) }
    }

    var remote: CloudSettingsEnvelope? {
        store.data(forKey: Self.key).flatMap(CloudSettingsEnvelope.decode)
    }

    /// Démarre l'écoute des modifications venues des autres appareils et réconcilie au lancement.
    func start(current: AppSettings, onRemoteChange: @escaping (AppSettings) -> Void) {
        self.onRemoteChange = onRemoteChange
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                object: store,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.reconcile(with: nil) }
            }
        }
        store.synchronize()
        reconcile(with: current)
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        onRemoteChange = nil
    }

    /// Une modification locale : on la date et on la publie.
    func localDidChange(_ settings: AppSettings) {
        let now = Date()
        localModifiedAt = now
        push(settings, at: now)
    }

    private var current: AppSettings?

    func remember(_ settings: AppSettings) { current = settings }

    private func reconcile(with local: AppSettings?) {
        if let local { current = local }
        guard let local = current else { return }
        switch SettingsSyncDecision.decide(local: local, localModifiedAt: localModifiedAt, remote: remote) {
        case .applyRemote:
            guard let remote else { return }
            localModifiedAt = remote.modifiedAt
            current = remote.settings
            onRemoteChange?(remote.settings)
        case .pushLocal:
            push(local, at: localModifiedAt ?? Date())
        case .nothing:
            break
        }
    }

    private func push(_ settings: AppSettings, at date: Date) {
        current = settings
        let envelope = CloudSettingsEnvelope(settings: settings, modifiedAt: date, device: SharedEnvironment.deviceName)
        guard let data = try? envelope.encoded() else { return }
        store.set(data, forKey: Self.key)
        store.synchronize()
    }
}
