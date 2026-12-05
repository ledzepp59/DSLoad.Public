import DSLoadKit
import SwiftUI

/// Demande du code de vérification en deux étapes (une seule fois par NAS et par appareil).
struct OTPPromptView: View {
    @Environment(AppModel.self) private var model
    let request: OTPRequest
    @State private var code = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 48))
                .foregroundStyle(.tint)
                .symbolEffect(.bounce, value: request.previousAttemptFailed)

            VStack(spacing: 6) {
                Text("Vérification en deux étapes")
                    .font(.title2.weight(.bold))
                Text("Saisissez le code à 6 chiffres affiché par votre application d'authentification pour **\(request.nas.name)**.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }

            TextField("000000", text: $code)
                .font(.system(size: 34, weight: .semibold, design: .monospaced))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 220)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                #if os(iOS)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                #endif
                .onChange(of: code) { _, value in
                    let digits = String(value.filter(\.isNumber).prefix(6))
                    if digits != value { code = digits }
                    if digits.count == 6 { submit() }
                }
                .onSubmit(submit)

            if request.previousAttemptFailed {
                Label("Code incorrect ou expiré, réessayez.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
            }

            Text("DSLoad mémorise ensuite cet appareil dans DSM (jeton conservé dans le Trousseau) : le code ne vous sera plus demandé.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack {
                Button("Annuler", role: .cancel) { model.submitOTP(nil) }
                    .keyboardShortcut(.cancelAction)
                Button("Valider", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(code.count < 6)
            }
        }
        .padding(28)
        .frame(minWidth: 380)
        .onAppear { focused = true }
        .interactiveDismissDisabled()
        .sensoryFeedback(.error, trigger: request.previousAttemptFailed)
    }

    private func submit() {
        guard code.count == 6 else { return }
        model.submitOTP(code)
    }
}

/// Approbation explicite d'un certificat auto-signé (épinglage de son empreinte SHA-256).
struct CertificateTrustView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var nas: NASConfiguration
    var host: String
    var sha256: String

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Certificat non reconnu", systemImage: "exclamationmark.shield.fill")
                .font(.title2.weight(.bold))
                .foregroundStyle(.orange)
            Text("**\(host)** (\(nas.name)) présente un certificat que macOS/iOS ne peut pas vérifier. C'est normal pour un NAS joint par son adresse IP locale avec le certificat d'origine de DSM.")
            Text("Ne l'approuvez que si vous êtes chez vous, sur votre réseau. Vérifiez si possible que l'empreinte correspond à celle affichée dans DSM → Sécurité → Certificat.")
                .foregroundStyle(.secondary)
            GroupBox("Empreinte SHA-256") {
                Text(CertificateFingerprint.display(sha256))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("Seul ce certificat précis sera accepté : si l'empreinte change un jour, DSLoad vous le redemandera.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Annuler", role: .cancel) { dismiss() }
                Button("Faire confiance à ce certificat") {
                    model.trustCertificate(nasID: nas.id, sha256: sha256)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(minWidth: 460)
    }
}
