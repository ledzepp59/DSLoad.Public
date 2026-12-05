import DSLoadKit
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var isDropTargeted = false
    @State private var editingNAS: NASConfiguration?
    @State private var showingSettings = false
    /// Sur iPhone, on ouvre directement la liste des téléchargements.
    @State private var compactColumn = NavigationSplitViewColumn.detail
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif

    var body: some View {
        @Bindable var model = model

        NavigationSplitView(preferredCompactColumn: $compactColumn) {
            SidebarView(editingNAS: $editingNAS, showingSettings: $showingSettings)
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
        } detail: {
            if model.nasList.isEmpty {
                WelcomeView { editingNAS = NASConfiguration.blank }
            } else if model.selection == .usage {
                UsageView()
            } else {
                TaskListView()
            }
        }
        .overlay(alignment: .bottom) {
            ToastOverlay(toast: model.toast)
        }
        .overlay {
            if isDropTargeted { DropHint() }
        }
        .dropDestination(for: String.self) { items, _ in
            let links = LinkExtractor.links(in: items.joined(separator: "\n"))
            model.receive(links, immediate: false)
            return !links.isEmpty
        } isTargeted: { isDropTargeted = $0 }
        .sheet(item: $model.draft) { draft in
            ComposerView(draft: draft)
                .environment(model)
        }
        .background {
            // Feuilles secondaires attachées à une autre vue pour ne pas entrer en conflit.
            Color.clear
                .sheet(item: $model.otpRequest) { request in
                    OTPPromptView(request: request)
                        .environment(model)
                }
                .sheet(item: $editingNAS) { nas in
                    NASEditorView(original: nas)
                        .environment(model)
                }
        }
        .task {
            // Mode démo : ouverture directe des réglages (captures d'écran automatiques).
            guard AppModel.isDemo, UserDefaults.standard.bool(forKey: "DSLoadDemoSettings") else { return }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            #if os(macOS)
            openSettings()
            #else
            showingSettings = true
            #endif
        }
        #if os(iOS)
        .sheet(isPresented: $showingSettings) {
            NavigationStack {
                SettingsView()
                    .environment(model)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("OK") { showingSettings = false }
                        }
                    }
            }
        }
        #endif
    }
}

extension NASConfiguration {
    /// Modèle de départ pour un nouveau NAS (compte habituel pré-rempli).
    static var blank: NASConfiguration {
        NASConfiguration(name: "", account: "", endpoints: [])
    }
}

/// Indication affichée pendant un glisser-déposer de liens.
private struct DropHint: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                Label("Déposez les liens pour les envoyer", systemImage: "arrow.down.to.line")
                    .font(.title3.weight(.semibold))
                    .padding()
                    .background(.regularMaterial, in: Capsule())
            }
            .padding(12)
            .allowsHitTesting(false)
            .transition(.opacity)
    }
}

/// Bandeau de confirmation / d'erreur en bas de la fenêtre.
struct ToastOverlay: View {
    var toast: Toast?

    var body: some View {
        ZStack {
            if let toast {
                Label(toast.message, systemImage: toast.systemImage)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(color(for: toast.style))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.bottom, 18)
                    .padding(.horizontal)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .id(toast.id)
            }
        }
        .animation(.spring(duration: 0.35), value: toast)
    }

    private func color(for style: Toast.Style) -> Color {
        switch style {
        case .success: .green
        case .info: .primary
        case .error: .red
        }
    }
}

/// Premier lancement : aucun NAS configuré.
struct WelcomeView: View {
    var addNAS: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "externaldrive.connected.to.line.below")
                .font(.system(size: 64, weight: .light))
                .foregroundStyle(.tint)
                .symbolEffect(.pulse, options: .repeating)
            VStack(spacing: 8) {
                Text("Bienvenue dans DSLoad")
                    .font(.largeTitle.weight(.bold))
                Text("Envoyez vos liens 1fichier (et bien d'autres) vers Download Station,\ndepuis Safari, le presse-papiers ou un simple glisser-déposer.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
            Button(action: addNAS) {
                Label("Ajouter un NAS Synology", systemImage: "plus")
                    .padding(.horizontal, 8)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
