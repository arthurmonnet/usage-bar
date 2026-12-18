import Foundation
import ServiceManagement

/// The editable account layout behind onboarding and settings. Nothing is written until `apply()`.
final class AccountSetup: ObservableObject {
    struct Item: Identifiable, Equatable {
        let id = UUID().uuidString
        let provider: Provider
        /// Absolute folder path.
        let home: String
        var label: String
        var enabled: Bool
        var groupID: String
        var signedIn: Bool?
        var plan: String?
        var email: String?

        var folder: String { WorkspaceStore.tildePath(home) }
        var providerName: String { provider == .claude ? "Claude" : provider.title }
    }

    struct Group: Identifiable, Equatable {
        let id: String
        var name: String
    }

    @Published var items: [Item]
    @Published var groups: [Group]
    @Published var menuBarGroup: String
    @Published var openAtLogin: Bool
    /// Used or left, and the menu bar's 5-hour limit. Saved with the rest.
    @Published var display = UsageDisplay.load()
    @Published var signingIn: [String: SignInSession] = [:]
    private let activityFallback: String?
    private let userHome: URL

    init(config: WorkspaceConfig?, detected: [DetectedAccount], menuBarGroup: String?,
         openAtLogin: Bool = SMAppService.mainApp.status == .enabled,
         userHome: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.userHome = userHome
        let source = config ?? WorkspaceStore.defaultConfig(detected, home: userHome)
        groups = source.workspaces.map { Group(id: $0.id, name: $0.name) }
        var items: [Item] = []
        for workspace in source.workspaces {
            for account in workspace.accounts where WorkspaceStore.setupProviders.contains(account.provider) {
                let home = WorkspaceStore.expand(account.home, home: userHome)
                guard !items.contains(where: { $0.groupID == workspace.id && $0.provider == account.provider && $0.home == home }) else { continue }
                let label = account.label?.trimmingCharacters(in: .whitespaces) ?? ""
                items.append(Item(provider: account.provider, home: home, label: label.isEmpty ? workspace.name : label,
                                  enabled: true, groupID: workspace.id))
            }
        }
        // Folders found on this Mac but not in the saved layout are offered, switched off.
        if config != nil {
            for account in detected where !items.contains(where: { $0.provider == account.provider && $0.home == account.home }) {
                items.append(Item(provider: account.provider, home: account.home, label: account.label,
                                  enabled: false, groupID: source.workspaces.first?.id ?? "default"))
            }
        }
        self.items = items
        activityFallback = source.activityFallback
        // Without a choice yet: the group holding the default Claude folder, the one most people use.
        let standardClaude = userHome.appendingPathComponent(".claude").standardizedFileURL.path
        self.menuBarGroup = menuBarGroup.flatMap { id in source.workspaces.contains { $0.id == id } ? id : nil }
            ?? items.first { $0.provider == .claude && $0.home == standardClaude }?.groupID
            ?? source.workspaces.first?.id ?? "default"
        self.openAtLogin = openAtLogin
    }

    // MARK: - Reading

    func items(in group: Group) -> [Item] { items.filter { $0.enabled && $0.groupID == group.id } }
    var suggestions: [Item] { items.filter { !$0.enabled } }
    var hasAntigravity: Bool { items.contains { $0.provider == .antigravity && $0.enabled } }

    func binding(_ id: String) -> Int? { items.firstIndex { $0.id == id } }

    /// Checks sign-ins off the main thread; usage plans come from the last refresh.
    func refreshStatus(plans: [String: String] = [:]) {
        let snapshot = items.map { ($0.id, $0.provider, $0.home) }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let results = snapshot.map { ($0.0, SignInStatus.check($0.1, home: $0.2), AccountEmail.read($0.1, home: $0.2)) }
            DispatchQueue.main.async {
                guard let self else { return }
                for (id, signedIn, email) in results {
                    guard let index = self.binding(id) else { continue }
                    self.items[index].signedIn = signedIn
                    self.items[index].email = signedIn == false ? nil : email
                    self.items[index].plan = plans["\(self.items[index].provider.rawValue):\(self.items[index].home)"]
                }
            }
        }
    }

    // MARK: - Editing

    /// Moves an account to the end of a group, or just before another account when `before` is given.
    func move(_ id: String, to group: String, before target: String? = nil) {
        guard id != target, let index = binding(id) else { return }
        var item = items.remove(at: index)
        let moved = item.groupID != group || !item.enabled
        item.groupID = group
        item.enabled = true
        if let target, let at = binding(target) {
            items.insert(item, at: at)
        } else if moved, let last = items.lastIndex(where: { $0.enabled && $0.groupID == group }) {
            items.insert(item, at: last + 1)
        } else {
            items.insert(item, at: index)
        }
    }

    /// A detected folder stays as a suggestion; an added one is forgotten (its folder is kept).
    func remove(_ id: String) {
        guard let index = binding(id) else { return }
        let detected = WorkspaceStore.detect(home: userHome).contains { $0.provider == items[index].provider && $0.home == items[index].home }
        if detected { items[index].enabled = false } else { items.remove(at: index) }
    }

    @discardableResult
    func addGroup(_ name: String = "New group") -> String {
        let id = WorkspaceStore.uniqueID(name, existing: groups.map(\.id))
        groups.append(Group(id: id, name: uniqueGroupName(name)))
        return id
    }

    func deleteGroup(_ id: String) {
        guard groups.count > 1, let target = groups.first(where: { $0.id != id })?.id else { return }
        for index in items.indices where items[index].groupID == id { items[index].groupID = target }
        groups.removeAll { $0.id == id }
        if menuBarGroup == id { menuBarGroup = target }
    }

    func uniqueGroupName(_ name: String) -> String {
        var candidate = name, counter = 2
        while groups.contains(where: { $0.name.caseInsensitiveCompare(candidate) == .orderedSame }) {
            candidate = "\(name) \(counter)"; counter += 1
        }
        return candidate
    }

    /// `~/.claude-side-projects` for "Side projects", never an existing folder. Antigravity has one fixed folder.
    func newHome(_ provider: Provider, label: String) -> String {
        if provider == .antigravity { return WorkspaceStore.expand(WorkspaceStore.antigravityHome, home: userHome) }
        let slug = WorkspaceStore.uniqueID(label, existing: [])
        let base = ".\(provider.rawValue)-" + (slug == "workspace" ? "account" : slug)
        var name = base, counter = 2
        while FileManager.default.fileExists(atPath: userHome.appendingPathComponent(name).path)
                || items.contains(where: { $0.home == userHome.appendingPathComponent(name).path }) {
            name = "\(base)-\(counter)"; counter += 1
        }
        return userHome.appendingPathComponent(name).standardizedFileURL.path
    }

    /// Adds the account to the group of the same name, or a new group named after it.
    @discardableResult
    func addAccount(_ provider: Provider, label: String, home: String, signedIn: Bool?) -> String {
        let name = label.trimmingCharacters(in: .whitespaces).isEmpty ? "Account" : label.trimmingCharacters(in: .whitespaces)
        let group = groups.first { $0.name.caseInsensitiveCompare(name) == .orderedSame
            && !items(in: $0).contains { $0.provider == provider } }?.id ?? addGroup(name)
        let email = signedIn == false ? nil : AccountEmail.read(provider, home: home)
        if let index = items.firstIndex(where: { $0.provider == provider && $0.home == home }) {
            items[index].label = name
            items[index].enabled = true
            items[index].groupID = group
            items[index].signedIn = signedIn
            items[index].email = email
            return items[index].id
        }
        var item = Item(provider: provider, home: home, label: name, enabled: true, groupID: group, signedIn: signedIn)
        item.email = email
        items.append(item)
        return item.id
    }

    // MARK: - Sign-in

    func signIn(_ id: String) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        let session = signingIn[id] ?? SignInSession(provider: item.provider, home: item.home)
        session.onSignedIn = { [weak self] in
            guard let self, let index = self.binding(id) else { return }
            self.items[index].signedIn = true
            self.items[index].email = AccountEmail.read(self.items[index].provider, home: self.items[index].home)
            self.signingIn[id] = nil
        }
        signingIn[id] = session
        session.start()
    }

    // MARK: - Saving

    func makeConfig() -> WorkspaceConfig {
        var workspaces: [WorkspaceConfig.Workspace] = groups.compactMap { group in
            let accounts = items(in: group).map {
                WorkspaceConfig.Account(provider: $0.provider, home: WorkspaceStore.tildePath($0.home, home: userHome),
                                        label: $0.label.trimmingCharacters(in: .whitespaces))
            }
            let name = group.name.trimmingCharacters(in: .whitespaces)
            return accounts.isEmpty ? nil : .init(id: group.id, name: name.isEmpty ? "Accounts" : name, accounts: accounts)
        }
        if workspaces.isEmpty {
            workspaces = [.init(id: groups.first?.id ?? "default", name: groups.first?.name ?? "Default", accounts: [])]
        }
        let fallback = activityFallback.flatMap { id in workspaces.contains { $0.id == id } ? id : nil }
        return WorkspaceConfig(workspaces: workspaces, activityFallback: fallback)
    }

    /// The menu bar group, or the first one kept when it ended up empty.
    var savedMenuBarGroup: String {
        let config = makeConfig()
        return config.workspaces.contains { $0.id == menuBarGroup } ? menuBarGroup : config.workspaces.first?.id ?? "default"
    }

    func apply(defaults: UserDefaults = .standard) throws {
        try WorkspaceStore.save(makeConfig(), home: userHome)
        defaults.set(savedMenuBarGroup, forKey: WorkspaceStore.selectionKey)
        display.save(defaults)
        let enabled = SMAppService.mainApp.status == .enabled
        if openAtLogin != enabled {
            if openAtLogin { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
        }
    }
}
