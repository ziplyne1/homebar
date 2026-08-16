import AppKit
import HomeBarKit
import ServiceManagement
import SwiftData
import SwiftUI

@main
struct HomeBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra("HomeBar", systemImage: menuBarIcon) {
            StatusMenuView(store: appDelegate.store)
                .modelContainer(appDelegate.modelContainer)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(store: appDelegate.store)
                .modelContainer(appDelegate.modelContainer)
        }
    }

    private var menuBarIcon: String {
        appDelegate.store.connectionState == .connected ? "house.fill" : "house"
    }
}

/// SwiftUI's MenuBarExtra content is built lazily, only when the user opens
/// the menu - so the websocket connection and IPC server can't be started
/// from a `.task` on that content, or they'd never start until someone
/// clicked the icon. `applicationDidFinishLaunching` fires once, at real
/// process launch, regardless of any UI interaction.
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = HomeBarStore()
    let modelContainer: ModelContainer = {
        let schema = Schema([WatchedEntity.self])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
        do {
            return try ModelContainer(for: schema, configurations: [configuration])
        } catch {
            fatalError("Could not create ModelContainer: \(error)")
        }
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        store.attach(modelContext: modelContainer.mainContext)
        store.start()
        try? SMAppService.mainApp.register()
    }
}
