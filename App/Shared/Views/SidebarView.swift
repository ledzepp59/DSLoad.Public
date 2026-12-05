import DSLoadKit
import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Binding var editingNAS: NASConfiguration?
    @Binding var showingSettings: Bool

    var body: some View {
        @Bindable var model = model

        List(selection: $model.selection) {
            Section {
                NavigationLink(value: SidebarItem.all) {
                    Label("Tous les NAS", systemImage: "square.stack.3d.up")
                }
                .badge(model.count(for: .active))
                NavigationLink(value: SidebarItem.usage) {
                    Label("Consommation", systemImage: "chart.bar.xaxis")
                }
            }

            Section("NAS") {
                ForEach(model.nasList) { nas in
                    NavigationLink(value: SidebarItem.nas(nas.id)) {
                        NASRow(nas: nas, state: model.state(nas.id))
                    }
                    .badge(model.count(for: .active, nasID: nas.id))
                    .contextMenu { menu(for: nas) }
                }
                Button {
                    editingNAS = NASConfiguration.blank
                } label: {
                    Label("Ajouter un NAS…", systemImage: "plus.circle")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .navigationTitle("DSLoad")
        .safeAreaInset(edge: .bottom) {
            if !model.activeItems.isEmpty {
                SpeedSummary(activeCount: model.activeItems.count, speed: model.totalSpeed)
                    .padding(10)
            }
        }
        #if os(iOS)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    showingSettings = true
                } label: {
                    Label("Réglages", systemImage: "gearshape")
                }
            }
        }
        #endif
    }

    @ViewBuilder
    private func menu(for nas: NASConfiguration) -> some View {
        Button("Se connecter / actualiser", systemImage: "arrow.clockwise") {
            Task { await model.connect(nas.id) }
        }
        Button("Modifier…", systemImage: "pencil") { editingNAS = nas }
        Button("Définir par défaut", systemImage: "star") { model.settings.defaultNASID = nas.id }
            .disabled(model.settings.defaultNAS?.id == nas.id)
        if let url = nas.orderedEndpoints.first?.baseURL {
            Link(destination: url) { Label("Ouvrir DSM dans le navigateur", systemImage: "safari") }
        }
        Divider()
        Button("Oublier cet appareil (redemander le code OTP)", systemImage: "key.slash") {
            model.forgetDevice(nas: nas.id)
        }
    }
}

/// Ligne d'un NAS : nom, adresse utilisée, état de la connexion.
struct NASRow: View {
    @Environment(AppModel.self) private var model
    var nas: NASConfiguration
    var state: NASState

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "externaldrive.fill")
                .foregroundStyle(.secondary)
                .overlay(alignment: .bottomTrailing) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 8, height: 8)
                        .overlay(Circle().stroke(.background, lineWidth: 1.5))
                        .offset(x: 3, y: 3)
                }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(nas.name)
                    if model.settings.defaultNAS?.id == nas.id {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.yellow)
                            .accessibilityLabel("NAS par défaut")
                    }
                }
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var statusColor: Color {
        switch state.phase {
        case .connected(.local): .green
        case .connected(.remote): .blue
        case .connecting, .idle: .gray
        case .needsLogin, .untrustedCertificate: .orange
        case .failed: .red
        }
    }

    private var statusText: String {
        let model = state.info?.model.map { "\($0) · " } ?? ""
        let temperature = state.info?.temperature.map { " · \($0) °C" } ?? ""
        switch state.phase {
        case .idle: return "En attente"
        case .connecting: return "Connexion…"
        case .connected(.local): return model + "Réseau local" + temperature
        case .connected(.remote): return model + "Accès distant" + temperature
        case .needsLogin: return "Connexion requise"
        case .untrustedCertificate: return "Certificat à approuver"
        case let .failed(message): return message.components(separatedBy: "\n").first?.trimmingCharacters(in: CharacterSet(charactersIn: " :")) ?? message
        }
    }
}

/// Débit total et nombre de téléchargements actifs.
struct SpeedSummary: View {
    var activeCount: Int
    var speed: Int64

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.title2)
                .foregroundStyle(.tint)
                .symbolEffect(.bounce, value: activeCount)
            VStack(alignment: .leading, spacing: 0) {
                Text(Formatting.speed(speed))
                    .font(.headline)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text(activeCount == 1 ? "1 téléchargement actif" : "\(activeCount) téléchargements actifs")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
        .animation(.default, value: speed)
    }
}
