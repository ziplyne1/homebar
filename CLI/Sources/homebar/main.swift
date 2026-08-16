// `homebar` - thin CLI that talks to the HomeBar menu bar app over a local
// Unix domain socket (see HomeBarKit.IPCClient). The app owns the actual
// Home Assistant websocket connection; this binary never touches the network
// itself, only the local IPC socket - so it doesn't matter how it's launched
// (shell, BTT, launchd, whatever).
import Foundation
import HomeBarKit

func die(_ message: String) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(1)
}

let USAGE = """
usage:
  homebar status                                  check the HomeBar app is running & connected
  homebar list                                    list all cached entity states
  homebar get <entity_id>                         print state + attributes for one entity
  homebar call <domain.service> [entity_id] [k=v...]  call a HA service

  add --json to `list`/`get` for machine-readable output
"""

func parseValue(_ s: String) -> JSONValue {
    switch s {
    case "true": return .bool(true)
    case "false": return .bool(false)
    default:
        if let d = Double(s) { return .double(d) }
        return .string(s)
    }
}

func printAttributes(_ attrs: [String: JSONValue]) {
    guard !attrs.isEmpty else { return }
    if let data = try? JSONSerialization.data(withJSONObject: attrs.asAnyDict, options: [.prettyPrinted, .sortedKeys]) {
        print(String(data: data, encoding: .utf8) ?? "")
    }
}

var args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { die(USAGE) }
args.removeFirst()

do {
    switch command {
    case "status":
        switch try IPCClient.send(.ping) {
        case .pong: print("ok")
        default: die("unexpected response")
        }

    case "list":
        let json = args.contains("--json")
        guard case .list(let entities) = try IPCClient.send(.list) else { die("unexpected response") }
        if json {
            let payload = entities.map { ["entity_id": $0.entityID, "state": $0.state] }
            if let data = try? JSONSerialization.data(withJSONObject: payload) {
                print(String(data: data, encoding: .utf8) ?? "[]")
            }
        } else {
            for e in entities.sorted(by: { $0.entityID < $1.entityID }) {
                print("\(e.entityID): \(e.state)")
            }
        }

    case "get":
        guard let entity = args.first else { die("usage: homebar get <entity_id>") }
        let json = args.contains("--json")
        guard case .entity(let snap) = try IPCClient.send(.get(entityID: entity)) else { die("no such entity: \(entity)") }
        if json {
            let payload: [String: Any] = ["entity_id": snap.entityID, "state": snap.state, "attributes": snap.attributes.asAnyDict]
            if let data = try? JSONSerialization.data(withJSONObject: payload) {
                print(String(data: data, encoding: .utf8) ?? "{}")
            }
        } else {
            print("state: \(snap.state)")
            printAttributes(snap.attributes)
        }

    case "call":
        guard let serviceArg = args.first else { die("usage: homebar call <domain.service> [entity_id] [k=v...]") }
        let parts = serviceArg.split(separator: ".", maxSplits: 1)
        guard parts.count == 2 else { die("service must be domain.service, e.g. light.turn_on") }

        var entityID: String?
        var data: [String: JSONValue] = [:]
        for a in args.dropFirst() {
            if let eq = a.firstIndex(of: "=") {
                data[String(a[a.startIndex..<eq])] = parseValue(String(a[a.index(after: eq)...]))
            } else {
                entityID = a
            }
        }
        switch try IPCClient.send(.call(domain: String(parts[0]), service: String(parts[1]), entityID: entityID, data: data)) {
        case .ok: print("ok")
        case .error(let msg): die(msg)
        default: die("unexpected response")
        }

    default:
        die(USAGE)
    }
} catch let e as IPCClientError {
    die(e.description)
}
