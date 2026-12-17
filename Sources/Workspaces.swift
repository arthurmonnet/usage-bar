import Foundation

struct UsageWorkspace: Identifiable {
    let id: String
    let name: String
    let profiles: [AccountProfile]
}

/// User-editable workspace layout stored in ~/.usage-bar/workspaces.json.
/// It only references provider home folders; it never contains credentials.
struct WorkspaceConfig: Codable, Equatable {
    struct Account: Codable, Equatable {
        var provider: Provider
        var home: String
    }

    struct Workspace: Codable, Equatable {
        var id: String
        var name: String
        var accounts: [Account]
    }

    var version = 1
    var workspaces: [Workspace]
}

/// A provider home folder found on this Mac.
struct DetectedAccount: Equatable {
    let provider: Provider
    let home: String
    let label: String
}

enum WorkspaceStore {
    static let selectionKey = "menu-workspace"
    static let supportedProviders: [Provider] = [.claude, .codex]

    static func configURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".usage-bar/workspaces.json")
    }

    static func load(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> WorkspaceConfig? {
        guard let data = try? Data(contentsOf: configURL(home: home)),
              let config = try? JSONDecoder().decode(WorkspaceConfig.self, from: data),
              !config.workspaces.isEmpty else { return nil }
        return config
    }

    static func save(_ config: WorkspaceConfig, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        let url = configURL(home: home)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(config).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    // MARK: - Discovery

    /// Finds `~/.claude*` and `~/.codex*` homes, plus custom homes declared in T3 Code.
    static func detect(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [DetectedAccount] {
        let fm = FileManager.default
        var found: [String: DetectedAccount] = [:]
        var order: [String] = []
        func add(_ provider: Provider, _ path: String, _ label: String?) {
            let path = URL(fileURLWithPath: NSString(string: path).expandingTildeInPath).standardizedFileURL.path
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue,
                  looksLikeHome(provider, path) else { return }
            let key = "\(provider.rawValue):\(path)"
            if found[key] == nil { order.append(key) }
            if found[key] == nil || label != nil {
                found[key] = DetectedAccount(provider: provider, home: path,
                    label: label ?? suffixLabel(URL(fileURLWithPath: path).lastPathComponent, provider: provider))
            }
        }
        let names = ((try? fm.contentsOfDirectory(atPath: home.path)) ?? []).sorted()
        for provider in supportedProviders {
            for name in names where matchesHomeName(name, provider: provider) {
                add(provider, home.appendingPathComponent(name).path, nil)
            }
        }
        for (provider, path, label) in t3Instances(home: home) { add(provider, path, label) }
        return order.compactMap { found[$0] }
    }

    static func matchesHomeName(_ name: String, provider: Provider) -> Bool {
        let base = ".\(provider.rawValue)"
        return name == base || (name.hasPrefix(base + "-") && name.count > base.count + 1)
    }

    static func looksLikeHome(_ provider: Provider, _ path: String) -> Bool {
        let fm = FileManager.default
        let markers = provider == .claude ? ["projects", "settings.json", ".credentials.json", ".claude.json"]
            : ["auth.json", "sessions", "config.toml"]
        return markers.contains { fm.fileExists(atPath: (path as NSString).appendingPathComponent($0)) }
    }

    static func suffixLabel(_ folder: String, provider: Provider) -> String {
        let suffix = folder.dropFirst(provider.rawValue.count + 1).drop { $0 == "-" }
        guard !suffix.isEmpty else { return "Default" }
        return suffix.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// T3 Code provider instances with an explicit home folder. Read-only.
    static func t3Instances(home: URL) -> [(Provider, String, String?)] {
        let settings = home.appendingPathComponent(".t3/userdata/settings.json")
        guard let data = try? Data(contentsOf: settings),
              let document = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let instances = document["providerInstances"] as? [String: [String: Any]] else { return [] }
        return instances.keys.sorted().compactMap { key in
            let instance = instances[key] ?? [:]
            let provider: Provider
            switch instance["driver"] as? String {
            case "claudeAgent": provider = .claude
            case "codex": provider = .codex
            default: return nil
            }
            let config = instance["config"] as? [String: Any]
            let path = (config?["homePath"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let resolved = path.isEmpty ? home.appendingPathComponent(".\(provider.rawValue)").path : path
            return (provider, resolved, (instance["displayName"] as? String).flatMap { workspaceLabel($0, provider: provider) })
        }
    }

    /// "Claude Personal" → "Personal". Returns nil when nothing is left.
    static func workspaceLabel(_ displayName: String, provider: Provider) -> String? {
        let words = displayName.split(separator: " ").filter {
            !["claude", "codex", "code", "openai", "chatgpt"].contains($0.lowercased())
        }
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    /// One workspace per label, at most one account per provider in each.
    static func defaultConfig(_ detected: [DetectedAccount]) -> WorkspaceConfig {
        var workspaces: [WorkspaceConfig.Workspace] = []
        for account in detected {
            let entry = WorkspaceConfig.Account(provider: account.provider, home: tildePath(account.home))
            if let index = workspaces.firstIndex(where: {
                $0.name.lowercased() == account.label.lowercased()
                    && !$0.accounts.contains { $0.provider == account.provider }
            }) {
                workspaces[index].accounts.append(entry)
            } else {
                let name = workspaces.contains { $0.name.lowercased() == account.label.lowercased() }
                    ? "\(account.label) \(workspaces.filter { $0.name.lowercased().hasPrefix(account.label.lowercased()) }.count + 1)"
                    : account.label
                workspaces.append(.init(id: uniqueID(name, existing: workspaces.map(\.id)), name: name, accounts: [entry]))
            }
        }
        if workspaces.isEmpty {
            workspaces = [.init(id: "default", name: "Default", accounts: supportedProviders.map {
                .init(provider: $0, home: "~/.\($0.rawValue)")
            })]
        }
        workspaces.sort { ($0.name == "Default" ? 0 : 1, $0.name) < ($1.name == "Default" ? 0 : 1, $1.name) }
        for index in workspaces.indices {
            workspaces[index].accounts.sort { $0.provider.rawValue < $1.provider.rawValue }
        }
        return WorkspaceConfig(workspaces: workspaces)
    }

    static func uniqueID(_ name: String, existing: [String]) -> String {
        let characters: [Character] = name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        let parts: [String] = characters.split(separator: "-").map { String($0) }
        let slug = parts.joined(separator: "-")
        let base = slug.isEmpty ? "workspace" : slug
        var candidate = base, counter = 2
        while existing.contains(candidate) { candidate = "\(base)-\(counter)"; counter += 1 }
        return candidate
    }

    static func tildePath(_ path: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        let root = home.standardizedFileURL.path
        return path == root ? "~" : path.hasPrefix(root + "/") ? "~" + path.dropFirst(root.count) : path
    }

    // MARK: - Resolution

    static func config(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> WorkspaceConfig {
        load(home: home) ?? defaultConfig(detect(home: home))
    }

    static func workspaces(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [UsageWorkspace] {
        resolve(config(home: home), home: home)
    }

    static func resolve(_ config: WorkspaceConfig, home: URL) -> [UsageWorkspace] {
        config.workspaces.map { workspace in
            var seen = Set<Provider>()
            let profiles = workspace.accounts.compactMap { account -> AccountProfile? in
                guard supportedProviders.contains(account.provider) || account.provider == .antigravity,
                      seen.insert(account.provider).inserted else { return nil }
                let expanded = account.home.hasPrefix("~") ? home.path + account.home.dropFirst() : account.home
                let path = URL(fileURLWithPath: expanded).standardizedFileURL.path
                let folder = account.provider == .antigravity ? ".gemini" : ".\(account.provider.rawValue)"
                let standard = home.appendingPathComponent(folder).standardizedFileURL.path
                return AccountProfile(id: "workspace:\(workspace.id):\(account.provider.rawValue)",
                    provider: account.provider, name: workspace.name, homePath: path,
                    usesCurrentHome: path == standard)
            }
            return UsageWorkspace(id: workspace.id, name: workspace.name, profiles: profiles)
        }
    }

    static func selected(_ defaults: UserDefaults = .standard,
                         in workspaces: [UsageWorkspace] = WorkspaceStore.workspaces()) -> String {
        let value = defaults.string(forKey: selectionKey)
        if let value, workspaces.contains(where: { $0.id == value }) { return value }
        return workspaces.first?.id ?? "default"
    }
}
