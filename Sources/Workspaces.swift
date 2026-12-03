import Foundation

struct UsageWorkspace: Identifiable {
    let id: String
    let name: String
    let profiles: [AccountProfile]
}

enum WorkspaceStore {
    static let selectionKey = "menu-workspace"

    static func workspaces(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [UsageWorkspace] {
        let settings = home.appendingPathComponent(".t3/userdata/settings.json")
        let document = (try? Data(contentsOf: settings))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let instances = document?["providerInstances"] as? [String: [String: Any]] ?? [:]
        let definitions: [(String, String, [(Provider, String, String)])] = [
            ("obvious", "Obvious", [(.claude, "claudeAgent", ".claude"), (.codex, "codex_obvious", ".codex-obvious")]),
            ("personal", "Personal", [(.claude, "claude_personal", ".claude-personal"), (.codex, "codex", ".codex")])
        ]
        return definitions.map { id, name, accounts in
            UsageWorkspace(id: id, name: name, profiles: accounts.map { provider, instanceID, fallback in
                let config = instances[instanceID]?["config"] as? [String: Any]
                let configured = (config?["homePath"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let path = configured.isEmpty ? home.appendingPathComponent(fallback).path
                    : NSString(string: configured).expandingTildeInPath
                return AccountProfile(id: "workspace:\(id):\(provider.rawValue)", provider: provider,
                    name: name, homePath: path, usesCurrentHome: path == home.appendingPathComponent(provider == .claude ? ".claude" : ".codex").path)
            })
        }
    }

    static func selected(_ defaults: UserDefaults = .standard) -> String {
        let value = defaults.string(forKey: selectionKey) ?? "obvious"
        return ["obvious", "personal"].contains(value) ? value : "obvious"
    }
}

