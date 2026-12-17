import Foundation

struct UsageWorkspace: Identifiable {
    let id: String
    let name: String
    let profiles: [AccountProfile]
    /// Receives local activity that has no unique known owner.
    var isActivityFallback = false
}

/// User-editable workspace layout stored in ~/.usage-bar/workspaces.json.
/// It only references provider home folders; it never contains credentials.
struct WorkspaceConfig: Codable, Equatable {
    struct Account: Codable, Equatable {
        var provider: Provider
        var home: String
        /// The account's own name ("Side projects"). Version 1 files have none: the group name stands in.
        var label: String? = nil
    }

    struct Workspace: Codable, Equatable {
        var id: String
        var name: String
        var accounts: [Account]
    }

    var version = 2
    var workspaces: [Workspace]
    /// Group whose accounts receive activity without a unique known owner. Nil: the default-home accounts.
    var activityFallback: String? = nil

    static let currentVersion = 2

    /// Version 1 had no labels and always fell back to the group with id "personal".
    mutating func upgrade() {
        guard version < Self.currentVersion else { return }
        if activityFallback == nil, workspaces.contains(where: { $0.id == "personal" }) { activityFallback = "personal" }
        version = Self.currentVersion
    }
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
    static let setupProviders: [Provider] = [.claude, .codex, .antigravity]
    /// Antigravity keeps one Google sign-in per Mac, in this folder.
    static let antigravityHome = "~/.gemini"

    static func configURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".usage-bar/workspaces.json")
    }

    static func load(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> WorkspaceConfig? {
        guard let data = try? Data(contentsOf: configURL(home: home)),
              var config = try? JSONDecoder().decode(WorkspaceConfig.self, from: data),
              !config.workspaces.isEmpty else { return nil }
        config.upgrade()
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

    /// Finds `~/.claude*` and `~/.codex*` homes, and Antigravity's `~/.gemini`.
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
        var result = order.compactMap { found[$0] }
        let gemini = home.appendingPathComponent(".gemini")
        if fm.fileExists(atPath: gemini.appendingPathComponent("antigravity-cli").path) {
            result.append(DetectedAccount(provider: .antigravity, home: gemini.standardizedFileURL.path, label: "Default"))
        }
        return result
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


    /// One workspace per label, at most one account per provider in each.
    static func defaultConfig(_ detected: [DetectedAccount],
                              home: URL = FileManager.default.homeDirectoryForCurrentUser) -> WorkspaceConfig {
        var workspaces: [WorkspaceConfig.Workspace] = []
        for account in detected {
            let entry = WorkspaceConfig.Account(provider: account.provider, home: tildePath(account.home, home: home),
                                                label: account.label)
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
        load(home: home) ?? defaultConfig(detect(home: home), home: home)
    }

    static func workspaces(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [UsageWorkspace] {
        resolve(config(home: home), home: home)
    }

    static func expand(_ path: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        let expanded = path.hasPrefix("~") ? home.path + path.dropFirst() : path
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }

    static func resolve(_ config: WorkspaceConfig, home: URL) -> [UsageWorkspace] {
        config.workspaces.map { workspace in
            var seen: [Provider: Int] = [:]
            var homes = Set<String>()
            let profiles = workspace.accounts.compactMap { account -> AccountProfile? in
                let path = expand(account.home, home: home)
                guard setupProviders.contains(account.provider),
                      homes.insert("\(account.provider.rawValue):\(path)").inserted else { return nil }
                // The first account of a provider keeps the version 1 id, so cached usage survives the upgrade.
                let count = seen[account.provider, default: 0]
                seen[account.provider] = count + 1
                let folder = account.provider == .antigravity ? ".gemini" : ".\(account.provider.rawValue)"
                let standard = home.appendingPathComponent(folder).standardizedFileURL.path
                let label = account.label?.trimmingCharacters(in: .whitespaces) ?? ""
                return AccountProfile(id: "workspace:\(workspace.id):\(account.provider.rawValue)" + (count == 0 ? "" : ":\(count + 1)"),
                    provider: account.provider, name: label.isEmpty ? workspace.name : label, homePath: path,
                    usesCurrentHome: path == standard)
            }
            return UsageWorkspace(id: workspace.id, name: workspace.name, profiles: profiles,
                                  isActivityFallback: workspace.id == config.activityFallback)
        }
    }

    static func selected(_ defaults: UserDefaults = .standard,
                         in workspaces: [UsageWorkspace] = WorkspaceStore.workspaces()) -> String {
        let value = defaults.string(forKey: selectionKey)
        if let value, workspaces.contains(where: { $0.id == value }) { return value }
        return workspaces.first?.id ?? "default"
    }
}
