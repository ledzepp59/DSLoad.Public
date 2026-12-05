import DSLoadKit
import SwiftUI

@main
struct DSLoadApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #else
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif

    @State private var model = AppModel.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        #if os(macOS)
        Window("DSLoad", id: "main") {
            mainContent
        }
        .defaultSize(width: 920, height: 600)
        .commands { DSLoadCommands(model: model) }
        .onChange(of: scenePhase) { _, phase in scenePhaseChanged(phase) }

        Settings {
            SettingsView()
                .environment(model)
        }

        MenuBarExtra {
            MenuBarContent()
                .environment(model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)
        #else
        WindowGroup {
            mainContent
        }
        .onChange(of: scenePhase) { _, phase in scenePhaseChanged(phase) }
        #endif
    }

    private var mainContent: some View {
        ContentView()
            .environment(model)
            .onOpenURL { model.handle(url: $0) }
            .task { model.start() }
    }

    private func scenePhaseChanged(_ phase: ScenePhase) {
        model.isInForeground = phase == .active
        switch phase {
        case .active:
            model.reconcileICloud()
            model.drainInbox()
            Task { await model.refreshAll() }
        case .background:
            model.saveUsage(force: true)
            #if os(iOS)
            BackgroundRefresh.schedule()
            #else
            break
            #endif
        default:
            model.saveUsage(force: true)
        }
    }
}
