import AppKit
import CryptoKit
import Foundation
import Security

/// Whether a provider folder holds a sign-in, read without touching any secret.
enum SignInStatus {
    /// Claude Code namespaces its Keychain login by configuration folder, except for the default one.
    static func claudeKeychainService(home: String,
                                      userHome: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        let standard = userHome.appendingPathComponent(".claude").standardizedFileURL.path
        let path = URL(fileURLWithPath: home).standardizedFileURL.path
        guard path != standard else { return "Claude Code-credentials" }
        let digest = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return "Claude Code-credentials-" + digest.prefix(8)
    }

    /// Nil when it can't be told from here, e.g. Codex logins kept in the Keychain.
    static func check(_ provider: Provider, home: String) -> Bool? {
        switch provider {
        case .claude:
            if FileManager.default.fileExists(atPath: (home as NSString).appendingPathComponent(".credentials.json")) { return true }
            return keychainItemExists(service: claudeKeychainService(home: home))
        case .codex:
            let url = URL(fileURLWithPath: home).appendingPathComponent("auth.json")
            if let data = try? Data(contentsOf: url),
               let auth = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return auth["tokens"] is [String: Any] || (auth["OPENAI_API_KEY"] as? String)?.isEmpty == false
            }
            let config = (try? String(contentsOf: URL(fileURLWithPath: home).appendingPathComponent("config.toml"), encoding: .utf8)) ?? ""
            return config.contains("cli_auth_credentials_store") && !config.contains("\"file\"") ? nil : false
        case .antigravity:
            return keychainItemExists(service: "gemini", account: "antigravity")
        case .grok, .kimi:
            return nil
        }
    }

    /// Attributes only: reading them never asks for Keychain access.
    static func keychainItemExists(service: String, account: String? = nil) -> Bool {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecMatchLimit as String: kSecMatchLimitOne,
                                    kSecReturnAttributes as String: true]
        if let account { query[kSecAttrAccount as String] = account }
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }
}

/// The email an account is signed in with, read from the provider's own files. Never touches the Keychain.
enum AccountEmail {
    static func read(_ provider: Provider, home: String,
                     userHome: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        switch provider {
        case .claude:
            // Claude Code keeps the default profile's settings next to the folder, not inside it.
            let folder = URL(fileURLWithPath: home).standardizedFileURL
            var files = [folder.appendingPathComponent(".claude.json")]
            if folder.path == userHome.appendingPathComponent(".claude").standardizedFileURL.path {
                files.insert(userHome.appendingPathComponent(".claude.json"), at: 0)
            }
            for file in files {
                guard let json = jsonObject(file),
                      let email = (json["oauthAccount"] as? [String: Any])?["emailAddress"] as? String,
                      !email.isEmpty else { continue }
                return email
            }
            return nil
        case .codex:
            guard let json = jsonObject(URL(fileURLWithPath: home).appendingPathComponent("auth.json")),
                  let token = (json["tokens"] as? [String: Any])?["id_token"] as? String else { return nil }
            return jwtClaim("email", in: token)
        case .antigravity, .grok, .kimi:
            return nil
        }
    }

    static func jwtClaim(_ name: String, in token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let value = claims[name] as? String, !value.isEmpty else { return nil }
        return value
    }

    private static func jsonObject(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

/// Signs one account in: the provider's own browser login, run in the background, watched until it lands.
final class SignInSession: ObservableObject {
    enum Phase: Equatable { case idle, waiting, signedIn, failed(String) }

    @Published private(set) var phase: Phase = .idle
    let provider: Provider
    let home: String
    var onSignedIn: () -> Void = {}
    private var process: Process?
    private var poll: Timer?
    private var loginURL: URL?
    private var startedAt = Date()

    init(provider: Provider, home: String) {
        self.provider = provider
        self.home = home
    }

    deinit { stop() }

    static func binary(_ name: String) -> String? { WorkspaceUsageClient.binary(name) }

    func start() {
        stop()
        startedAt = Date()
        loginURL = nil
        try? FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        switch provider {
        case .claude, .codex, .antigravity:
            let name = provider == .claude ? "claude" : provider == .codex ? "codex" : "agy"
            guard let binary = Self.binary(name) else {
                phase = .failed(provider == .claude ? "Install Claude Code first, then try again."
                    : provider == .codex ? "Install the Codex CLI first, then try again."
                    : "Install the Antigravity CLI first, then try again.")
                return
            }
            run(binary, arguments: provider == .claude ? ["auth", "login"] : ["login"])
        case .grok, .kimi:
            return
        }
        phase = .waiting
        poll = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.check() }
    }

    /// Reopens the sign-in page, or starts over when it is gone.
    func openAgain() {
        if let loginURL, process?.isRunning == true { NSWorkspace.shared.open(loginURL) } else { start() }
    }

    func stop() {
        poll?.invalidate()
        poll = nil
        if process?.isRunning == true { process?.terminate() }
        process = nil
    }

    private func check() {
        guard phase == .waiting else { return }
        if SignInStatus.check(provider, home: home) == true {
            stop()
            phase = .signedIn
            onSignedIn()
        } else if Date().timeIntervalSince(startedAt) > 600 {
            stop()
            phase = .failed("Sign-in timed out. Try again.")
        }
    }

    private func run(_ binary: String, arguments: [String]) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: binary)
        task.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "CLAUDECODE")
        env.removeValue(forKey: "CLAUDE_CONFIG_DIR")
        let standard = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude").standardizedFileURL.path
        if provider == .claude, URL(fileURLWithPath: home).standardizedFileURL.path != standard { env["CLAUDE_CONFIG_DIR"] = home }
        if provider == .codex { env["CODEX_HOME"] = home }
        let gemini = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini").standardizedFileURL.path
        if provider == .antigravity, URL(fileURLWithPath: home).standardizedFileURL.path != gemini { env["GEMINI_HOME"] = home }
        env["PATH"] = ([URL(fileURLWithPath: binary).deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin"]
            + (env["PATH"] ?? "/usr/bin:/bin").split(separator: ":").map(String.init)).joined(separator: ":")
        task.environment = env
        task.standardInput = FileHandle.nullDevice
        let output = Pipe()
        task.standardOutput = output
        task.standardError = output
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let text = String(decoding: handle.availableData, as: UTF8.self)
            guard let match = text.range(of: #"https://[^\s"'<>]+"#, options: .regularExpression) else { return }
            let url = URL(string: String(text[match]))
            DispatchQueue.main.async { if self?.loginURL == nil { self?.loginURL = url } }
        }
        task.terminationHandler = { [weak self] finished in
            output.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async {
                guard let self, self.phase == .waiting else { return }
                self.check()
                // A login that needs a terminal: hand it to Terminal and keep watching for the result.
                if self.phase == .waiting, finished.terminationStatus != 0 { self.openInTerminal(binary, arguments) }
            }
        }
        do {
            try task.run()
            process = task
        } catch {
            openInTerminal(binary, arguments)
        }
    }

    private func openInTerminal(_ binary: String, _ arguments: [String]) {
        func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let standard = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude").standardizedFileURL.path
        var prefix = ""
        if provider == .claude, URL(fileURLWithPath: home).standardizedFileURL.path != standard { prefix = "CLAUDE_CONFIG_DIR=\(quote(home)) " }
        if provider == .codex { prefix = "CODEX_HOME=\(quote(home)) " }
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("usage-bar-sign-in-\(UUID().uuidString).command")
        let body = "#!/bin/sh\nrm -f \"$0\"\n\(prefix)\(([binary] + arguments).map(quote).joined(separator: " "))\n"
        guard (try? body.write(to: script, atomically: true, encoding: .utf8)) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        open(["-a", "Terminal", script.path])
    }

    private func open(_ arguments: [String]) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = arguments
        try? task.run()
    }
}

/// Which account new terminal sessions use, per provider, through one sourced file.
/// Nothing is swapped: each account keeps its own folder and sign-in.
enum TerminalAccounts {
    static let switchable: [Provider] = [.claude, .codex]
    static let envURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".usage-bar/shell-env")
    static let hookMarker = "# Usage Bar: account switching"
    static var hookLine: String { "[ -f \"$HOME/.usage-bar/shell-env\" ] && . \"$HOME/.usage-bar/shell-env\"  \(hookMarker)" }

    static func enabledKey(_ provider: Provider) -> String { "terminal-switching-\(provider.rawValue)" }
    static func activeKey(_ provider: Provider) -> String { "terminal-account-\(provider.rawValue)" }

    static func isEnabled(_ provider: Provider, _ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: enabledKey(provider))
    }

    /// The folder new sessions use: the chosen one, else the provider's default.
    static func activeHome(_ provider: Provider, _ defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: activeKey(provider))
            ?? WorkspaceStore.expand("~/.\(provider.rawValue)")
    }

    static func shellFiles(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        return shell.hasSuffix("bash") ? [home.appendingPathComponent(".bash_profile")] : [home.appendingPathComponent(".zshrc")]
    }

    static func hookInstalled(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        shellFiles(home: home).allSatisfy { ((try? String(contentsOf: $0, encoding: .utf8)) ?? "").contains(hookMarker) }
    }

    static func installHook(home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        for file in shellFiles(home: home) {
            var text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            guard !text.contains(hookMarker) else { continue }
            if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
            text += "\n" + hookLine + "\n"
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
    }

    static func envFile(_ defaults: UserDefaults = .standard,
                        userHome: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        var lines = ["# Written by Usage Bar. New terminal sessions use these accounts; change them in Usage Bar."]
        for provider in switchable where isEnabled(provider, defaults) {
            let home = URL(fileURLWithPath: activeHome(provider, defaults)).standardizedFileURL.path
            let standard = userHome.appendingPathComponent(".\(provider.rawValue)").standardizedFileURL.path
            let variable = provider == .claude ? "CLAUDE_CONFIG_DIR" : "CODEX_HOME"
            lines.append(home == standard ? "unset \(variable)" : "export \(variable)=\(quote(home))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func write(_ defaults: UserDefaults = .standard) {
        try? FileManager.default.createDirectory(at: envURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try? envFile(defaults).write(to: envURL, atomically: true, encoding: .utf8)
    }

    static func setActive(_ provider: Provider, home: String, _ defaults: UserDefaults = .standard) {
        defaults.set(WorkspaceStore.expand(home), forKey: activeKey(provider))
        write(defaults)
    }

    static func setEnabled(_ provider: Provider, _ enabled: Bool, _ defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: enabledKey(provider))
        write(defaults)
    }
}
