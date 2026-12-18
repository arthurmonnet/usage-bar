import Foundation

@main enum WorkspaceTests {
    static func require(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() { fatalError(message) }
    }

    static func main() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("usage-workspace-test-\(UUID())")
        defer { try? FileManager.default.removeItem(at: temp) }
        let fm = FileManager.default
        func make(_ path: String, marker: String) throws {
            let dir = temp.appendingPathComponent(path)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            fm.createFile(atPath: dir.appendingPathComponent(marker).path, contents: Data("{}".utf8))
        }
        // Fresh Mac with only the standard homes: one Default workspace, ready to use.
        try make(".claude", marker: "settings.json")
        try make(".codex", marker: "auth.json")
        try make(".codexbar", marker: "auth.json")
        try fm.createDirectory(at: temp.appendingPathComponent(".claude-empty"), withIntermediateDirectories: true)
        var workspaces = WorkspaceStore.workspaces(home: temp)
        require(workspaces.count == 1 && workspaces[0].name == "Default" && workspaces[0].profiles.count == 2,
                "Standard homes form one Default workspace; unrelated or empty folders are ignored")
        require(workspaces[0].profiles.allSatisfy(\.usesCurrentHome), "Standard homes use the default keychain namespace")

        // Antigravity is found by its CLI folder and joins the Default group.
        try fm.createDirectory(at: temp.appendingPathComponent(".gemini/antigravity-cli"), withIntermediateDirectories: true)
        let withAntigravity = WorkspaceStore.workspaces(home: temp)
        require(withAntigravity.count == 1 && withAntigravity[0].profiles.map(\.provider) == [.antigravity, .claude, .codex]
                && withAntigravity[0].profiles[0].usesCurrentHome, "Detect Antigravity's single sign-in")
        try fm.removeItem(at: temp.appendingPathComponent(".gemini"))

        // Extra homes are grouped by suffix. Settings of other apps are never read.
        try make(".claude-work", marker: "projects")
        try make(".codex-work", marker: "sessions")
        let custom = temp.appendingPathComponent(".claude-work")
        try make("custom-side", marker: "projects")
        let settings = temp.appendingPathComponent(".t3/userdata")
        try fm.createDirectory(at: settings, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["providerInstances": [
            "claude_side": ["driver": "claudeAgent", "displayName": "Claude Side Project", "config": ["homePath": temp.appendingPathComponent("custom-side").path]]
        ]]).write(to: settings.appendingPathComponent("settings.json"))
        workspaces = WorkspaceStore.workspaces(home: temp)
        require(workspaces.map(\.name) == ["Default", "Work"], "Group homes by suffix, Default first; ignore other apps' settings")
        let side = workspaces[1].profiles.first { $0.provider == .claude }!
        require(side.homePath == custom.standardizedFileURL.path && !side.usesCurrentHome, "A suffixed home has its own configuration")
        let customEnvironment = WorkspaceUsageClient.environment(side)
        let defaultEnvironment = WorkspaceUsageClient.environment(workspaces[0].profiles[0])
        require(defaultEnvironment["CLAUDE_CONFIG_DIR"] == nil, "Do not hash the default Claude directory into a different credential service")
        require(customEnvironment["CLAUDE_CONFIG_DIR"] == custom.standardizedFileURL.path, "Pass the custom configuration to Claude")

        // A saved file wins over detection, stores no secrets and is private.
        try WorkspaceStore.save(WorkspaceConfig(workspaces: [
            .init(id: "obvious", name: "Obvious", accounts: [.init(provider: .claude, home: "~/.claude"), .init(provider: .codex, home: "~/.codex-work")]),
            .init(id: "personal", name: "Personal", accounts: [.init(provider: .claude, home: "~/custom-side"), .init(provider: .codex, home: "~/.codex"), .init(provider: .codex, home: "~/.codex-work")])
        ]), home: temp)
        workspaces = WorkspaceStore.workspaces(home: temp)
        require(workspaces.map(\.id) == ["obvious", "personal"], "Saved layout replaces detection")
        require(workspaces[1].profiles.map(\.provider) == [.claude, .codex, .codex]
                && workspaces[1].profiles.map(\.id) == ["workspace:personal:claude", "workspace:personal:codex", "workspace:personal:codex:2"],
                "A group can hold several accounts of one provider; the first keeps its version 1 id")
        require(workspaces[1].profiles.allSatisfy { $0.name == "Personal" }, "Unlabeled accounts take the group name")

        // Version 1 files: no labels, and activity without an owner went to the "personal" group.
        try JSONSerialization.data(withJSONObject: ["version": 1, "workspaces": [
            ["id": "obvious", "name": "Obvious", "accounts": [["provider": "claude", "home": "~/.claude"]]],
            ["id": "personal", "name": "Personal", "accounts": [["provider": "codex", "home": "~/.codex"]]],
        ]]).write(to: WorkspaceStore.configURL(home: temp))
        let upgraded = WorkspaceStore.load(home: temp)!
        require(upgraded.version == 2 && upgraded.activityFallback == "personal", "Upgrade version 1 and keep its activity fallback")
        require(WorkspaceStore.resolve(upgraded, home: temp).map(\.isActivityFallback) == [false, true], "Mark the fallback group")

        // Labels name accounts independently of their group.
        var labeled = upgraded
        labeled.workspaces[1].accounts.append(.init(provider: .claude, home: "~/.claude-work", label: "Side projects"))
        labeled.workspaces[1].accounts[0].label = "  "
        let labeledProfiles = WorkspaceStore.resolve(labeled, home: temp)[1].profiles
        require(labeledProfiles.map(\.name) == ["Personal", "Side projects"], "Use the account label, or the group name when blank")
        var duplicate = labeled
        duplicate.workspaces[1].accounts.append(.init(provider: .claude, home: "~/.claude-work/", label: "Again"))
        require(WorkspaceStore.resolve(duplicate, home: temp)[1].profiles.count == 2, "The same folder is listed once per group")
        try WorkspaceStore.save(WorkspaceConfig(workspaces: [
            .init(id: "obvious", name: "Obvious", accounts: [.init(provider: .claude, home: "~/.claude"), .init(provider: .codex, home: "~/.codex-work")]),
            .init(id: "personal", name: "Personal", accounts: [.init(provider: .claude, home: "~/custom-side"), .init(provider: .codex, home: "~/.codex"), .init(provider: .codex, home: "~/.codex-work")])
        ]), home: temp)
        workspaces = WorkspaceStore.workspaces(home: temp)
        require(workspaces[0].profiles[1].homePath == temp.appendingPathComponent(".codex-work").standardizedFileURL.path, "Expand ~ against home")
        let mode = (try fm.attributesOfItem(atPath: WorkspaceStore.configURL(home: temp).path)[.posixPermissions] as? NSNumber)?.intValue
        require(mode == 0o600, "Config file is readable by the user only")

        let defaults = UserDefaults(suiteName: "usage-workspace-test-\(UUID())")!
        defer { defaults.removeObject(forKey: WorkspaceStore.selectionKey) }
        require(WorkspaceStore.selected(defaults, in: workspaces) == "obvious", "Default status context is the first workspace")
        defaults.set("personal", forKey: WorkspaceStore.selectionKey)
        require(WorkspaceStore.selected(defaults, in: workspaces) == "personal", "Persist the selected status context independently")
        defaults.set("deleted", forKey: WorkspaceStore.selectionKey)
        require(WorkspaceStore.selected(defaults, in: workspaces) == "obvious", "Recover invalid display selections")

        let usage = WorkspaceUsageClient.parseClaude([
            "rate_limits_available": true,
            "rate_limits": ["five_hour": ["utilization": 12], "seven_day": ["utilization": 20]]
        ], plan: "Claude Max")
        require(usage?.windows.count == 2 && usage?.plan == "Claude Max", "Parse account-scoped Claude quotas")
        let antigravity = WorkspaceUsageClient.parseAntigravity(["command": ["name": "usage", "data": [
            "groups": [
                ["name": "Gemini Models", "buckets": [
                    ["window": "weekly", "remaining_fraction": 0.75, "reset_time": "2026-12-16T16:17:21Z"],
                    ["window": "5h", "remaining_fraction": 1.0, "reset_time": "1970-01-01T00:00:00Z"]
                ]],
                ["name": "Claude and GPT models", "buckets": [
                    ["window": "weekly", "remaining_fraction": 0.25],
                    ["window": "5h", "remaining_fraction": -1.0]
                ]]
            ]
        ]]])
        require(antigravity?.windows.map(\.shortLabel) == ["Gemini · 5h", "Gemini · Week", "Claude/GPT · Week"],
                "Keep separate Antigravity quota groups and skip invalid percentages")
        require(antigravity?.windows.map(\.usedPercent) == [0, 25, 75], "Show used percentages consistently")
        require(antigravity?.windows.first?.resetsAt == nil && antigravity?.windows[1].resetsAt != nil,
                "An unset Antigravity reset is not a due reset")
        let codex = UsageAPI.parseCodexRateLimits(["result": ["rateLimits": [
            "secondary": ["usedPercent": 25, "windowDurationMins": 10080],
            "individualLimit": ["remainingPercent": 82, "resetsAt": 2000000000]
        ]]])
        require(codex?.windows.last?.usedPercent == 18 && codex?.windows.last?.durationMinutes == nil,
                "Preserve monthly credits without inventing a monthly pace duration")

        // Histories from two credentials can share/copied transcripts. Count each response once.
        let now = Date()
        let personalID = "workspace:personal:codex"
        let obviousID = "workspace:obvious:codex"
        let first = ActivityRecord(id: "same-request", timestamp: now.timeIntervalSince1970,
            provider: .codex, model: "gpt-6.1-sol", input: 100, cached: 200, write: 0,
            writeLong: 0, output: 20, accountID: personalID)
        var other = first
        other.id = "work-request"
        other.accountID = obviousID
        let snapshot = ActivitySnapshot.aggregate([first, first, other], now: now)
        let window = snapshot.window(.day)
        require(window.total(.codex).tokens == 640, "Account totals retain provider totals and deduplication")
        require(window.total(accountID: personalID).tokens == 320 && window.total(accountID: obviousID).tokens == 320,
                "Separate personal and professional activity")
        require(window.unassigned.tokens == 0, "Known account records stay assigned")
        var anonymous = first
        anonymous.id = "older-anonymous-request"
        anonymous.accountID = nil
        let mixed = ActivitySnapshot.aggregate([first, anonymous], now: now).window(.day)
        require(mixed.total(accountID: personalID).tokens == 320 && mixed.unassigned.tokens == 320
                && mixed.total(nil).tokens == 640, "Preserve unknown historical consumption without assigning it to a current login")
        var anonymousCopy = first
        anonymousCopy.accountID = nil
        for copies in [[first, anonymousCopy], [anonymousCopy, first]] {
            let recovered = ActivitySnapshot.aggregate(copies, now: now).window(.day)
            require(recovered.total(accountID: personalID).tokens == 320 && recovered.unassigned.tokens == 0
                    && recovered.total(nil).tokens == 320,
                    "A legacy anonymous copy must not hide the known owner of the same response")
            require(abs(recovered.total(accountID: personalID).cost - window.total(accountID: personalID).cost) < 1e-10,
                    "Recovering an owner must preserve the response's cost and count it once")
        }
        other.id = first.id
        let conflict = ActivitySnapshot.aggregate([first, other], now: now).window(.day)
        require(conflict.total(nil).tokens == 320 && conflict.unassigned.tokens == 320,
                "Conflicting copied identities remain unassigned and count once")
        for copies in [[first, anonymousCopy, other], [anonymousCopy, other, first], [other, first, anonymousCopy]] {
            let conflicting = ActivitySnapshot.aggregate(copies, now: now).window(.day)
            require(conflicting.total(nil).tokens == 320 && conflicting.unassigned.tokens == 320,
                    "Anonymous copies must never resolve a conflict between two known owners")
        }
        let fallbackAccounts: [Provider: String] = [.codex: personalID, .claude: "workspace:personal:claude"]
        var anonymousClaude = anonymous
        anonymousClaude.id = "anonymous-claude"
        anonymousClaude.provider = .claude
        let fallback = ActivitySnapshot.aggregate([anonymous, anonymousClaude, other, first], now: now,
                                                 fallbackAccounts: fallbackAccounts).window(.day)
        require(fallback.unassigned.tokens == 0 && fallback.total(accountID: personalID).tokens == 640
                && fallback.total(accountID: "workspace:personal:claude").tokens == 320
                && fallback.total(nil).tokens == 960,
                "Route ambiguous responses to the chosen Personal fallback by provider without duplicating totals")

        // Existing caches lack account IDs. Recover Codex identity from its metadata header,
        // preserve archived requests, and keep older anonymous Claude activity unassigned.
        let codexHome = URL(fileURLWithPath: workspaces[1].profiles[1].homePath!)
        let archive = codexHome.appendingPathComponent("archived_sessions")
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["tokens": ["account_id": "fixture-owner"]])
            .write(to: codexHome.appendingPathComponent("auth.json"))
        let stamp = ISO8601DateFormatter().string(from: now)
        let events: [[String: Any]] = [
            ["type": "session_meta", "payload": ["creator_account_id": "fixture-owner"]],
            ["type": "turn_context", "payload": ["model": "gpt-6.1-sol"]],
            ["type": "token_usage_record", "timestamp": stamp, "payload": [
                "response_id": "archived-response", "usage": ["input_tokens": 300, "cached_input_tokens": 200, "output_tokens": 20]]]
        ]
        var lines = Data()
        for event in events {
            lines.append(try JSONSerialization.data(withJSONObject: event))
            lines.append(10)
        }
        try lines.write(to: archive.appendingPathComponent("session.jsonl"))
        let cacheURL = temp.appendingPathComponent("index.bin")
        let index = ActivityIndex(cacheURL: cacheURL, workspaces: workspaces)
        let read = index.scan(now: now.addingTimeInterval(1)).window(.day)
        require(read.total(accountID: personalID).tokens == 320, "Attribute archived Codex logs using owner identity")
        // A file entry of the version 1 JSON index, as written for this transcript.
        let archived = (FileManager.default.enumerator(at: archive, includingPropertiesForKeys: nil)?.allObjects as! [URL])
            .first { $0.pathExtension == "jsonl" }!
        func legacyEntry(keepOwner: Bool, ownerChecked: Bool?) throws -> [String: Any] {
            let data = try Data(contentsOf: archived)
            var state = ActivityParserState(), records: [ActivityRecord] = []
            for line in data.split(separator: 10) {
                records += ActivityParser.parse(Data(line), provider: .codex, state: &state, fallbackID: "legacy")
            }
            if !keepOwner { state.ownerAccountID = nil }
            let attributes = try FileManager.default.attributesOfItem(atPath: archived.path)
            var entry: [String: Any] = [
                "inode": (attributes[.systemFileNumber] as! NSNumber).uint64Value, "offset": data.count, "size": data.count,
                "modified": (attributes[.modificationDate] as! Date).timeIntervalSince1970, "indexedSince": 0,
                "guardBytes": data.suffix(64).base64EncodedString(), "modelMetadataVersion": 1,
                "state": try JSONSerialization.jsonObject(with: JSONEncoder().encode(state)),
                "records": try JSONSerialization.jsonObject(with: JSONEncoder().encode(records))]
            if let ownerChecked { entry["ownerChecked"] = ownerChecked }
            return entry
        }
        func migrate(_ files: [String: [String: Any]], to name: String) throws -> URL {
            let legacyURL = temp.appendingPathComponent(name + ".json")
            try JSONSerialization.data(withJSONObject: ["version": 1, "files": files]).write(to: legacyURL)
            _ = ActivityIndex(cacheURL: temp.appendingPathComponent(name + ".bin"), legacyURL: legacyURL, workspaces: workspaces)
                .scan(now: now.addingTimeInterval(1))
            return temp.appendingPathComponent(name + ".bin")
        }
        // Before account attribution existed, a session could be cached and then archived.
        // Its deleted original and its identified archive must still count as one owned response.
        let deletedOriginal = codexHome.appendingPathComponent("sessions/deleted-original.jsonl").path
        let recoveredURL = try migrate([archived.path: try legacyEntry(keepOwner: true, ownerChecked: true),
                                        deletedOriginal: try legacyEntry(keepOwner: false, ownerChecked: true)], to: "recovered")
        let recoveredArchive = ActivityIndex(cacheURL: recoveredURL, workspaces: workspaces).scan(now: now.addingTimeInterval(1))
        for period in ActivityPeriod.allCases {
            let recoveredWindow = recoveredArchive.window(period)
            require(recoveredWindow.total(accountID: personalID).tokens == 320
                    && recoveredWindow.unassigned.tokens == 0 && recoveredWindow.total(nil).tokens == 320,
                    "Archived identity recovers a deleted anonymous copy in every period")
        }

        // Simulate the previous cache schema, which did not retain an owner field.
        let ownerlessURL = try migrate([archived.path: try legacyEntry(keepOwner: false, ownerChecked: nil),
                                        deletedOriginal: try legacyEntry(keepOwner: false, ownerChecked: true)], to: "ownerless")
        let warm = ActivityIndex(cacheURL: ownerlessURL, workspaces: workspaces).scan(now: now.addingTimeInterval(2))
        require(warm.bytesRead == 0 && warm.window(.day).total(accountID: personalID).tokens == 320,
                "Account attribution survives a warm restart")
        try FileManager.default.removeItem(at: archived)
        let missing = ActivityIndex(cacheURL: ownerlessURL, workspaces: workspaces).scan(now: now.addingTimeInterval(3))
        require(missing.window(.day).total(accountID: personalID).tokens == 320,
                "Retain attributed consumption after an archived transcript disappears")
        try setupTests()
        // Account emails come from the providers' own files.
        let emailRoot = FileManager.default.temporaryDirectory.appendingPathComponent("usage-bar-email-\(UUID().uuidString)")
        try fm.createDirectory(at: emailRoot.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try fm.createDirectory(at: emailRoot.appendingPathComponent(".claude-side"), withIntermediateDirectories: true)
        try fm.createDirectory(at: emailRoot.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try #"{"oauthAccount":{"emailAddress":"main@example.com"}}"#.write(to: emailRoot.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)
        try #"{"oauthAccount":{"emailAddress":"side@example.com"}}"#.write(to: emailRoot.appendingPathComponent(".claude-side/.claude.json"), atomically: true, encoding: .utf8)
        let claims = Data(#"{"email":"codex@example.com"}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        try #"{"tokens":{"id_token":"e30.\#(claims).sig"}}"#.write(to: emailRoot.appendingPathComponent(".codex/auth.json"), atomically: true, encoding: .utf8)
        require(AccountEmail.read(.claude, home: emailRoot.appendingPathComponent(".claude").path, userHome: emailRoot) == "main@example.com",
                "The default Claude profile keeps its email next to the folder")
        require(AccountEmail.read(.claude, home: emailRoot.appendingPathComponent(".claude-side").path, userHome: emailRoot) == "side@example.com",
                "Other Claude profiles keep their email inside the folder")
        require(AccountEmail.read(.codex, home: emailRoot.appendingPathComponent(".codex").path, userHome: emailRoot) == "codex@example.com",
                "Codex emails come from the login's identity token")
        require(AccountEmail.read(.codex, home: emailRoot.appendingPathComponent(".missing").path, userHome: emailRoot) == nil,
                "A folder without a login has no email")
        try? fm.removeItem(at: emailRoot)

        print("Workspace tests passed")
    }

    static func setupTests() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("usage-setup-test-\(UUID())")
        defer { try? fm.removeItem(at: home) }
        for (folder, marker) in [(".claude", "settings.json"), (".claude-side", "projects"), (".codex", "auth.json")] {
            try fm.createDirectory(at: home.appendingPathComponent(folder), withIntermediateDirectories: true)
            fm.createFile(atPath: home.appendingPathComponent(folder).appendingPathComponent(marker).path, contents: Data("{}".utf8))
        }
        let detected = WorkspaceStore.detect(home: home)

        // First launch: everything found is on, grouped by label, and the default Claude folder's group is in the menu bar.
        let fresh = AccountSetup(config: nil, detected: detected, menuBarGroup: nil, openAtLogin: false, userHome: home)
        require(fresh.items.count == 3 && fresh.items.allSatisfy(\.enabled) && fresh.suggestions.isEmpty, "Onboarding starts with every account found")
        require(fresh.groups.map(\.name) == ["Default", "Side"] && fresh.menuBarGroup == "default", "Default group first, in the menu bar")

        // Labels, moves and new groups end up in the saved file.
        let side = fresh.items.first { $0.home.hasSuffix(".claude-side") }!
        fresh.items[fresh.binding(side.id)!].label = "Side projects"
        let personal = fresh.addGroup("Personal")
        fresh.move(side.id, to: personal)
        fresh.groups[0].name = "Work"
        fresh.menuBarGroup = personal
        var config = fresh.makeConfig()
        require(config.workspaces.map(\.name) == ["Work", "Personal"], "Empty groups are dropped on save")
        require(config.workspaces[1].accounts == [.init(provider: .claude, home: "~/.claude-side", label: "Side projects")],
                "Accounts keep their label and a ~ path")
        require(fresh.savedMenuBarGroup == personal, "Keep the chosen menu bar group")
        fresh.deleteGroup(personal)
        require(fresh.items.first { $0.id == side.id }?.groupID == "default" && fresh.menuBarGroup == "default",
                "Deleting a group keeps its accounts in another group")

        // Saved layouts offer folders found later, switched off.
        config = WorkspaceConfig(workspaces: [.init(id: "work", name: "Work", accounts: [.init(provider: .claude, home: "~/.claude", label: "Work")])])
        let settings = AccountSetup(config: config, detected: detected, menuBarGroup: "work", openAtLogin: false, userHome: home)
        require(settings.suggestions.map(\.folder).sorted() == [home.path + "/.claude-side", home.path + "/.codex"].map { WorkspaceStore.tildePath($0) }.sorted(),
                "Offer detected folders that aren't in the layout")
        let codex = settings.suggestions.first { $0.provider == .codex }!
        settings.move(codex.id, to: "work")
        settings.remove(codex.id)
        require(settings.suggestions.contains { $0.id == codex.id }, "Removing a detected folder turns it back into a suggestion")

        // New accounts get their own folder, never an existing one, and their own group.
        require(settings.newHome(.claude, label: "Side") == home.appendingPathComponent(".claude-side-2").path, "Skip existing folders")
        require(settings.newHome(.codex, label: "Client A") == home.appendingPathComponent(".codex-client-a").path, "Slug the label")
        require(settings.newHome(.antigravity, label: "x") == home.appendingPathComponent(".gemini").path, "Antigravity has one folder")
        let added = settings.addAccount(.codex, label: "Client A", home: home.appendingPathComponent(".codex-client-a").path, signedIn: true)
        let addedItem = settings.items.first { $0.id == added }!
        require(settings.groups.first { $0.id == addedItem.groupID }?.name == "Client A", "A new account gets a group named after it")
        let again = settings.addAccount(.claude, label: "Client A", home: home.appendingPathComponent(".claude-client-a").path, signedIn: true)
        require(settings.items.first { $0.id == again }?.groupID == addedItem.groupID, "Same label, other provider: same group")
        try settings.apply(defaults: UserDefaults(suiteName: "usage-setup-\(UUID())")!)
        require(WorkspaceStore.load(home: home)?.workspaces.map(\.name) == ["Work", "Client A"], "Apply writes the layout")

        // Keychain names match Claude Code's, and switching writes plain exports.
        require(SignInStatus.claudeKeychainService(home: "/Users/arthur/.claude-personal", userHome: URL(fileURLWithPath: "/Users/arthur"))
                == "Claude Code-credentials-09e0bdbc", "Namespaced Claude Keychain item")
        require(SignInStatus.claudeKeychainService(home: "/Users/arthur/.claude/", userHome: URL(fileURLWithPath: "/Users/arthur"))
                == "Claude Code-credentials", "Default Claude Keychain item")
        let defaults = UserDefaults(suiteName: "usage-switch-\(UUID())")!
        defaults.set(true, forKey: TerminalAccounts.enabledKey(.claude))
        defaults.set(home.appendingPathComponent(".claude-side").path, forKey: TerminalAccounts.activeKey(.claude))
        defaults.set(true, forKey: TerminalAccounts.enabledKey(.codex))
        defaults.set(home.appendingPathComponent(".codex").path, forKey: TerminalAccounts.activeKey(.codex))
        let env = TerminalAccounts.envFile(defaults, userHome: home)
        require(env.contains("export CLAUDE_CONFIG_DIR='\(home.appendingPathComponent(".claude-side").path)'") && env.contains("unset CODEX_HOME"),
                "Export a chosen folder; unset the variable for the default one")
        defaults.set(false, forKey: TerminalAccounts.enabledKey(.codex))
        require(!TerminalAccounts.envFile(defaults, userHome: home).contains("CODEX_HOME"), "Leave providers without switching alone")
        try TerminalAccounts.installHook(home: home)
        try TerminalAccounts.installHook(home: home)
        let rc = try String(contentsOf: TerminalAccounts.shellFiles(home: home)[0], encoding: .utf8)
        require(rc.components(separatedBy: TerminalAccounts.hookMarker).count == 2 && TerminalAccounts.hookInstalled(home: home),
                "Add the shell line once")
    }
}
