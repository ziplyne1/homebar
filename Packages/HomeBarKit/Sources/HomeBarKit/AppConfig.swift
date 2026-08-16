// HomeBar's own credential file at ~/.config/homebar/config.json. On first
// run, if that doesn't exist yet but ~/.config/hacli/config.json does (the
// old CLI-only tool this app replaces), we seed from it so the user isn't
// asked to re-enter their HA URL/token.
import Foundation

public enum AppConfigStore {
    public static var configPath: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/homebar/config.json")
    }

    private static var legacyHacliPath: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/hacli/config.json")
    }

    public static func load() -> HAConfig? {
        if let config = readConfig(at: configPath) {
            return config
        }
        if let legacy = readConfig(at: legacyHacliPath) {
            save(legacy)
            return legacy
        }
        return nil
    }

    public static func save(_ config: HAConfig) {
        let dir = configPath.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let obj: [String: Any] = ["base_url": config.baseURL, "token": config.token]
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        try? data.write(to: configPath, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configPath.path)
    }

    private static func readConfig(at url: URL) -> HAConfig? {
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let base = obj["base_url"] as? String,
              let token = obj["token"] as? String
        else { return nil }
        return HAConfig(baseURL: base, token: token)
    }
}
