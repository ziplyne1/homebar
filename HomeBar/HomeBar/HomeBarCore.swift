// Non-UI runtime: owns the HA websocket connection and the IPC socket that
// `homebar` (the CLI) talks to. Deliberately not @MainActor / not
// @Observable - HAWebSocketClient and IPCServer both call back from their own
// background threads, and IPC requests need to be answered synchronously
// from those threads without bouncing through the main actor. HomeBarStore
// wraps this for the UI.
import Foundation
import HomeBarKit

nonisolated final class HomeBarCore: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshots: [String: EntitySnapshot] = [:]
    private var restClient: HARestClient?

    var onUpdate: (@Sendable (String, EntitySnapshot) -> Void)?
    var onStateChange: (@Sendable (HAConnectionState) -> Void)?
    var onLog: (@Sendable (String) -> Void)?

    private var wsClient: HAWebSocketClient?
    private var ipcServer: IPCServer?

    // A prior generation's HAWebSocketClient can linger in the background
    // for a bit after stop() (closing its socket wakes a blocked read, but
    // that still takes a moment to unwind) and, without this guard, its
    // eventual `.disconnected` callback would land after a newer generation
    // already reported `.connected` - stomping the UI back to "disconnected"
    // even though the current connection is fine.
    private var generation = 0

    func start(config: HAConfig, watchedEntityIDs: [String]) {
        stop()
        lock.lock()
        generation += 1
        let myGeneration = generation
        lock.unlock()

        let rest = HARestClient(config: config)
        restClient = rest

        // The websocket subscription only reports *changes* - prime with a
        // live REST fetch so entities that haven't changed since launch
        // aren't stuck showing nothing.
        for entityID in watchedEntityIDs {
            do {
                let (status, data) = try rest.request("GET", "/api/states/\(entityID)")
                guard status == 200, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    onLog?("priming \(entityID) failed: HA returned \(status)")
                    continue
                }
                let attrs = (obj["attributes"] as? [String: Any]) ?? [:]
                let snap = EntitySnapshot(
                    entityID: entityID,
                    state: obj["state"] as? String ?? "unknown",
                    attributes: attrs.mapValues { JSONValue(any: $0) }
                )
                lock.lock(); snapshots[entityID] = snap; lock.unlock()
                onUpdate?(entityID, snap)
            } catch {
                onLog?("priming \(entityID) failed: \(error)")
            }
        }

        let client = HAWebSocketClient(config: config, entities: watchedEntityIDs)
        client.onStateChange = { [weak self] state in
            guard let self, self.isCurrentGeneration(myGeneration) else { return }
            self.onStateChange?(state)
        }
        client.onLog = { [weak self] message in self?.onLog?(message) }
        client.onEntityUpdate = { [weak self] entityID, state in
            guard let self, self.isCurrentGeneration(myGeneration) else { return }
            let attrs = (state["attributes"] as? [String: Any]) ?? [:]
            let snap = EntitySnapshot(
                entityID: entityID,
                state: state["state"] as? String ?? "unknown",
                attributes: attrs.mapValues { JSONValue(any: $0) }
            )
            self.lock.lock(); self.snapshots[entityID] = snap; self.lock.unlock()
            self.onUpdate?(entityID, snap)
        }
        client.start()
        wsClient = client

        let server = IPCServer()
        server.onRequest = { [weak self] request in self?.handle(request) ?? .error("HomeBar core is shutting down") }
        server.onLog = { [weak self] message in self?.onLog?(message) }
        do {
            try server.start()
            ipcServer = server
        } catch {
            onLog?("IPC server failed to start: \(error)")
        }
    }

    private func isCurrentGeneration(_ g: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return generation == g
    }

    func stop() {
        wsClient?.stop(); wsClient = nil
        ipcServer?.stop(); ipcServer = nil
        restClient = nil
        lock.lock(); snapshots.removeAll(); lock.unlock()
    }

    private func handle(_ request: IPCRequest) -> IPCResponse {
        switch request {
        case .ping:
            return .pong

        case .list:
            lock.lock(); let all = Array(snapshots.values); lock.unlock()
            return .list(all)

        case .get(let entityID):
            // Only entities in the watched list get pushed live updates over
            // the websocket, so a cached value for anything else (or even a
            // watched entity that just hasn't changed) can't be trusted as
            // current - always fetch live, and only fall back to whatever's
            // cached if Home Assistant can't be reached right now.
            guard let restClient else {
                lock.lock(); let cached = snapshots[entityID]; lock.unlock()
                if let cached { return .entity(cached) }
                return .error("HomeBar isn't connected to Home Assistant")
            }
            do {
                let (status, data) = try restClient.request("GET", "/api/states/\(entityID)")
                guard status == 200, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    return .error("Home Assistant returned \(status) for \(entityID)")
                }
                let attrs = (obj["attributes"] as? [String: Any]) ?? [:]
                let snap = EntitySnapshot(
                    entityID: entityID,
                    state: obj["state"] as? String ?? "unknown",
                    attributes: attrs.mapValues { JSONValue(any: $0) }
                )
                lock.lock(); snapshots[entityID] = snap; lock.unlock()
                return .entity(snap)
            } catch {
                lock.lock(); let cached = snapshots[entityID]; lock.unlock()
                if let cached { return .entity(cached) }
                return .error("\(error)")
            }

        case .call(let domain, let service, let entityID, let data):
            guard let restClient else { return .error("HomeBar isn't connected to Home Assistant") }
            var body = data.asAnyDict
            if let entityID { body["entity_id"] = entityID }
            do {
                let (status, respData) = try restClient.request("POST", "/api/services/\(domain)/\(service)", body: body)
                guard (200...299).contains(status) else {
                    return .error("Home Assistant returned \(status): \(String(data: respData, encoding: .utf8) ?? "")")
                }
                return .ok
            } catch {
                return .error("\(error)")
            }
        }
    }
}
