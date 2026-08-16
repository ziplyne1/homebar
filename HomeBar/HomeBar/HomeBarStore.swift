import Foundation
import SwiftData
import HomeBarKit
import Observation

@MainActor
@Observable
final class HomeBarStore {
    private(set) var connectionState: HAConnectionState = .disconnected
    private(set) var entities: [String: EntitySnapshot] = [:]
    private(set) var config: HAConfig?
    var lastError: String?

    var configured: Bool { config != nil }

    private let core = HomeBarCore()
    private var modelContext: ModelContext?
    private var started = false

    func attach(modelContext: ModelContext) {
        self.modelContext = modelContext
    }

    func start() {
        guard !started else { return }
        started = true
        reload()
    }

    /// Re-reads config + the watched-entity list from SwiftData and
    /// (re)connects. Call after editing either.
    func reload() {
        core.stop()

        core.onUpdate = { [weak self] entityID, snap in
            guard let self else { return }
            Task { @MainActor in self.entities[entityID] = snap }
        }
        core.onStateChange = { [weak self] state in
            guard let self else { return }
            Task { @MainActor in self.connectionState = state }
        }
        core.onLog = { message in
            FileLogger.log(message)
            #if DEBUG
            print("[HomeBar] \(message)")
            #endif
        }

        guard let config = AppConfigStore.load() else {
            self.config = nil
            connectionState = .disconnected
            return
        }
        self.config = config
        core.start(config: config, watchedEntityIDs: watchedEntityIDs())
    }

    func saveConfig(baseURL: String, token: String) {
        AppConfigStore.save(HAConfig(baseURL: baseURL, token: token))
        reload()
    }

    /// Call after adding/removing a WatchedEntity so the websocket
    /// subscription picks up the new list.
    func entitiesChanged() {
        reload()
    }

    /// Fire-and-forget service call over the local IPC socket. IPCClient.send
    /// blocks on socket I/O, so this hops off the main actor; the resulting
    /// state change (if any) arrives back through the normal websocket ->
    /// onUpdate path, not as a return value here.
    func call(domain: String, service: String, entityID: String?, data: [String: JSONValue] = [:]) {
        Task.detached {
            do {
                if case .error(let message) = try IPCClient.send(.call(domain: domain, service: service, entityID: entityID, data: data)) {
                    FileLogger.log("service call \(domain).\(service) failed: \(message)")
                }
            } catch {
                FileLogger.log("service call \(domain).\(service) failed: \(error)")
            }
        }
    }

    private func watchedEntityIDs() -> [String] {
        guard let modelContext else { return [] }
        let descriptor = FetchDescriptor<WatchedEntity>(sortBy: [SortDescriptor(\.sortOrder)])
        return (try? modelContext.fetch(descriptor))?.map(\.entityID) ?? []
    }
}
