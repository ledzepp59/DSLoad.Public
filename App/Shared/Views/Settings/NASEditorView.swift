import DSLoadKit
import SwiftUI

/// Ajout / modification d'un NAS. Les secrets (mot de passe, graine TOTP) partent
/// directement dans le Trousseau et ne sont jamais réaffichés.
struct NASEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let original: NASConfiguration
    @State private var name: String
    @State private var account: String
    @State private var password = ""
    @State private var localAddress: String
    @State private var remoteAddress: String
    @State private var quickConnectID: String
    @State private var destination: String
    @State private var totpSeed = ""
    @State private var removeTOTP = false
    @State private var trusted: [String]
    @State private var confirmingDeletion = false
    @State private var showingFolderPicker = false
    @State private var diagnostic: [DiagnosticStep] = []
    @State private var isDiagnosing = false

    private var isNew: Bool { !model.nasList.contains { $0.id == original.id } }

    init(original: NASConfiguration) {
        self.original = original
        _name = State(initialValue: original.name)
        _account = State(initialValue: original.account)
        _localAddress = State(initialValue: original.endpoints.first { $0.kind == .local }?.displayString ?? "")
        _remoteAddress = State(initialValue: original.endpoints.first { $0.kind == .remote }?.displayString ?? "")
        _destination = State(initialValue: original.defaultDestination)
        _quickConnectID = State(initialValue: original.quickConnectID ?? "")
        _trusted = State(initialValue: original.trustedCertificateSHA256)
    }

    private var endpoints: [NASEndpoint] {
        [NASEndpoint(parsing: localAddress, kind: .local), NASEndpoint(parsing: remoteAddress, kind: .remote)].compactMap { $0 }
    }

    private var addressError: String? {
        if !localAddress.isEmpty && NASEndpoint(parsing: localAddress, kind: .local) == nil { return "Adresse locale invalide." }
        if !remoteAddress.isEmpty && NASEndpoint(parsing: remoteAddress, kind: .remote) == nil { return "Adresse distante invalide." }
        return nil
    }

    private var totpError: String? {
        guard !totpSeed.isEmpty else { return nil }
        return TOTP(base32OrURI: totpSeed) == nil ? "Clé secrète non reconnue (attendu : clé Base32 ou lien otpauth://)." : nil
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && !account.isEmpty
            && (!endpoints.isEmpty || !quickConnectID.trimmingCharacters(in: .whitespaces).isEmpty)
            && addressError == nil
            && totpError == nil
            && (!isNew || !password.isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Nom", text: $name, prompt: Text("Bureau"))
                    TextField("Compte", text: $account)
                        .textContentType(.username)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    SecureField("Mot de passe", text: $password, prompt: Text(isNew ? "Obligatoire" : "Inchangé"))
                        .textContentType(.password)
                } header: {
                    Text("Compte DSM")
                } footer: {
                    Text(model.settings.iCloudSync
                         ? "Le mot de passe est enregistré dans le Trousseau iCloud : vos autres appareils Apple le reçoivent (version signée)."
                         : "Le mot de passe est enregistré dans le Trousseau de cet appareil uniquement.")
                }

                Section {
                    TextField("Réseau local", text: $localAddress, prompt: Text("192.168.1.10"))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                    TextField("Accès distant", text: $remoteAddress, prompt: Text("monnas.synology.me:5001"))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                    TextField("QuickConnect", text: $quickConnectID, prompt: Text("monnas (facultatif)"))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    if let addressError {
                        Label(addressError, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    }
                } header: {
                    Text("Adresses")
                } footer: {
                    Text("DSLoad essaie l'adresse locale puis bascule automatiquement sur l'accès distant hors de chez vous. Sans « http:// », HTTPS est utilisé (port 5001 par défaut). Avec un identifiant QuickConnect (celui de CE NAS, DSM → Panneau de configuration → Accès externe), DSLoad obtient aussi les adresses de Synology, y compris un relais qui fonctionne sans redirection de port.")
                }

                Section {
                    HStack {
                        TextField("Dossier par défaut", text: $destination, prompt: Text("Dossier par défaut de Download Station"))
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                        if !isNew {
                            Button {
                                showingFolderPicker = true
                            } label: {
                                Image(systemName: "folder")
                            }
                            .help("Parcourir les dossiers du NAS")
                        }
                    }
                } header: {
                    Text("Destination")
                } footer: {
                    Text("Dossier partagé, par exemple « video/Films ». Vide : celui défini dans Download Station.")
                }

                Section {
                    if original.generatesOTP && !removeTOTP {
                        LabeledContent("Codes générés par DSLoad") {
                            Button("Désactiver", role: .destructive) { removeTOTP = true }
                        }
                    } else {
                        SecureField("Clé secrète (facultatif)", text: $totpSeed, prompt: Text("Clé Base32 ou lien otpauth://"))
                        if let totpError {
                            Label(totpError, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                        } else if let generator = TOTP(base32OrURI: totpSeed) {
                            TimelineView(.periodic(from: .now, by: 1)) { context in
                                LabeledContent("Code actuel") {
                                    HStack(spacing: 6) {
                                        Text(generator.code(at: context.date))
                                            .font(.system(.body, design: .monospaced))
                                        Text("(\(generator.secondsRemaining(at: context.date)) s)")
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                } header: {
                    Text("Vérification en deux étapes")
                } footer: {
                    Text("Par défaut, le code OTP vous est demandé une seule fois : DSLoad enregistre ensuite cet appareil comme « de confiance » dans DSM. Si vous renseignez la clé secrète de votre application d'authentification, DSLoad générera lui-même les codes : pratique, mais la clé est alors un second facteur stocké sur cet appareil (Trousseau).")
                }

                if !trusted.isEmpty {
                    Section("Certificats approuvés") {
                        ForEach(trusted, id: \.self) { fingerprint in
                            Text(CertificateFingerprint.display(fingerprint))
                                .font(.system(.caption, design: .monospaced))
                                .lineLimit(2)
                        }
                        .onDelete { trusted.remove(atOffsets: $0) }
                        Button("Tout retirer", role: .destructive) { trusted.removeAll() }
                    }
                }

                if !isNew {
                    Section {
                        Button {
                            Task {
                                isDiagnosing = true
                                diagnostic = await model.diagnose(nas: original.id)
                                isDiagnosing = false
                            }
                        } label: {
                            HStack {
                                Label("Tester la connexion", systemImage: "stethoscope")
                                if isDiagnosing {
                                    Spacer()
                                    ProgressView().controlSize(.small)
                                }
                            }
                        }
                        .disabled(isDiagnosing)
                        ForEach(diagnostic) { step in
                            DiagnosticRow(step: step)
                        }
                    } header: {
                        Text("Diagnostic")
                    } footer: {
                        Text("Teste les adresses enregistrées (enregistrez d'abord vos modifications), le certificat, Download Station, File Station et le compte, sans demander de code.")
                    }

                    Section {
                        Button("Supprimer ce NAS", role: .destructive) { confirmingDeletion = true }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isNew ? "Nouveau NAS" : name)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "Ajouter" : "Enregistrer", action: save)
                        .disabled(!canSave)
                }
            }
            .confirmationDialog("Supprimer « \(name) » ?", isPresented: $confirmingDeletion, titleVisibility: .visible) {
                Button("Supprimer", role: .destructive) {
                    model.remove(nas: original.id)
                    dismiss()
                }
            } message: {
                Text("Les identifiants enregistrés dans le Trousseau seront effacés. Les téléchargements sur le NAS ne sont pas touchés.")
            }
            .sheet(isPresented: $showingFolderPicker) {
                FolderPickerView(nas: original) { destination = $0 }
                    .environment(model)
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 560, minHeight: 560, idealHeight: 640)
        #endif
    }

    private func save() {
        var configuration = original
        configuration.name = name.trimmingCharacters(in: .whitespaces)
        configuration.account = account.trimmingCharacters(in: .whitespaces)
        // On conserve les identifiants d'adresse existants pour ne pas perdre l'historique.
        configuration.endpoints = endpoints.map { endpoint in
            var endpoint = endpoint
            if let existing = original.endpoints.first(where: { $0.kind == endpoint.kind }) { endpoint.id = existing.id }
            return endpoint
        }
        configuration.defaultDestination = NASConfiguration.normalizeDestination(destination)
        let quickConnect = quickConnectID.trimmingCharacters(in: .whitespaces)
        configuration.quickConnectID = quickConnect.isEmpty ? nil : quickConnect
        configuration.trustedCertificateSHA256 = trusted
        let seed: String? = removeTOTP ? "" : (totpSeed.isEmpty ? nil : totpSeed)
        model.save(nas: configuration, password: password.isEmpty ? nil : password, totpSeed: seed)
        dismiss()
    }
}

private struct DiagnosticRow: View {
    let step: DiagnosticStep

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .font(.body)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title).font(.callout.weight(.medium))
                Text(step.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .padding(.vertical, 1)
    }

    private var symbol: String {
        switch step.outcome {
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .failure: "xmark.octagon.fill"
        case .skipped: "minus.circle"
        }
    }

    private var color: Color {
        switch step.outcome {
        case .success: .green
        case .warning: .orange
        case .failure: .red
        case .skipped: .secondary
        }
    }
}
