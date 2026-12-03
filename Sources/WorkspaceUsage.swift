import Foundation
import Darwin

/// A bounded read-only CLI control connection. No user/model messages are sent.
private final class QuotaProbe {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let complete = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var buffer = Data()
    private var stopped = false

    func send(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        try? input.fileHandleForWriting.write(contentsOf: data + Data([10]))
    }

    func run(executable: String, arguments: [String], environment: [String: String],
             initial: [String: Any], receive: @escaping ([String: Any], QuotaProbe) -> Bool) -> Bool {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { [self] handle in
            let chunk = handle.availableData
            lock.lock()
            defer { lock.unlock() }
            guard !stopped else { return }
            if chunk.isEmpty {
                stopped = true
                complete.signal()
                return
            }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 10) {
                let line = Data(buffer[..<newline])
                buffer.removeSubrange(...newline)
                guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                if receive(message, self) {
                    stopped = true
                    complete.signal()
                    return
                }
            }
            // Only quota/control replies are expected.
            if buffer.count > 4_000_000 {
                stopped = true
                complete.signal()
            }
        }
        do { try process.run() } catch {
            output.fileHandleForReading.readabilityHandler = nil
            return false
        }
        send(initial)
        let finished = complete.wait(timeout: .now() + 30) == .success
        lock.lock()
        stopped = true
        lock.unlock()
        output.fileHandleForReading.readabilityHandler = nil
        if process.isRunning {
            process.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) { [process] in
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
        try? input.fileHandleForWriting.close()
        return finished
    }
}

enum WorkspaceUsageClient {
    static func binary(_ name: String) -> String? {
        if let existing = AccountStore.executable(name) { return existing }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [home.appendingPathComponent(".local/bin/\(name)").path,
                          "/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    static func environment(_ profile: AccountProfile) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "CLAUDECODE")
        if profile.provider == .claude {
            env.removeValue(forKey: "CLAUDE_CONFIG_DIR")
            if !profile.usesCurrentHome { env["CLAUDE_CONFIG_DIR"] = profile.homePath }
            env["ENABLE_CLAUDEAI_MCP_SERVERS"] = "false"
            env["CLAUDE_CODE_AUTO_CONNECT_IDE"] = "0"
            env["CLAUDE_CODE_IDE_SKIP_AUTO_INSTALL"] = "1"
        } else {
            env["CODEX_HOME"] = profile.homePath
        }
        return env
    }

    static func fetch(_ profile: AccountProfile) -> (ProviderUsage?, String) {
        profile.provider == .claude ? claude(profile) : codex(profile)
    }

    static func parseClaude(_ value: [String: Any], plan: String?) -> ProviderUsage? {
        guard value["rate_limits_available"] as? Bool == true,
              let limits = value["rate_limits"] as? [String: Any] else { return nil }
        var windows: [UsageWindow] = []
        for (key, label, short, minutes) in [
            ("five_hour", "5 hours", "5h", 300),
            ("seven_day", "Weekly", "W", 10_080)
        ] {
            guard let row = limits[key] as? [String: Any],
                  let used = (row["utilization"] as? NSNumber)?.doubleValue, used.isFinite else { continue }
            windows.append(UsageWindow(label: label, shortLabel: short, usedPercent: used,
                resetsAt: UsageAPI.parseDate(row["resets_at"]), durationMinutes: minutes))
        }
        for key in limits.keys.sorted() where key.hasPrefix("seven_day_") {
            guard let row = limits[key] as? [String: Any],
                  let used = (row["utilization"] as? NSNumber)?.doubleValue else { continue }
            let name = row["display_name"] as? String ?? key.replacingOccurrences(of: "seven_day_", with: "").capitalized
            windows.append(UsageWindow(label: name, shortLabel: name, usedPercent: used,
                resetsAt: UsageAPI.parseDate(row["resets_at"]), durationMinutes: 10_080))
        }
        for row in limits["model_scoped"] as? [[String: Any]] ?? [] {
            guard let name = row["display_name"] as? String,
                  let used = (row["utilization"] as? NSNumber)?.doubleValue, used.isFinite else { continue }
            windows.append(UsageWindow(label: name, shortLabel: name, usedPercent: used,
                resetsAt: UsageAPI.parseDate(row["resets_at"]), durationMinutes: 10_080))
        }
        if let spend = limits["spend"] as? [String: Any], spend["enabled"] as? Bool == true,
           let used = spend["used"] as? [String: Any], let limit = spend["limit"] as? [String: Any],
           used["currency"] as? String == limit["currency"] as? String,
           used["exponent"] as? Int == limit["exponent"] as? Int,
           let amount = (used["amount_minor"] as? NSNumber)?.doubleValue,
           let budget = (limit["amount_minor"] as? NSNumber)?.doubleValue, budget > 0 {
            windows.append(UsageWindow(label: "Monthly spend", shortLabel: "Spend",
                usedPercent: amount / budget * 100, resetsAt: nil, durationMinutes: nil))
        }
        return windows.isEmpty ? nil : ProviderUsage(windows: windows, fetchedAt: Date(), plan: plan)
    }

    private static func claude(_ profile: AccountProfile) -> (ProviderUsage?, String) {
        guard let binary = binary("claude") else { return (nil, "Claude CLI unavailable") }
        var result: ProviderUsage?
        var plan: String?
        var failure = "Claude usage unavailable"
        let probe = QuotaProbe()
        let finished = probe.run(executable: binary, arguments: [
            "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
            "--no-session-persistence", "--setting-sources", "user",
            "--settings", "{\"disableAllHooks\":true}",
            "--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}", "--tools", ""
        ], environment: environment(profile), initial: [
            "type": "control_request", "request_id": "init", "request": ["subtype": "initialize"]
        ]) { message, connection in
            guard message["type"] as? String == "control_response",
                  let response = message["response"] as? [String: Any] else { return false }
            if response["subtype"] as? String == "error" {
                failure = "Claude could not read this account's limits"
                return true
            }
            let value = response["response"] as? [String: Any] ?? [:]
            if response["request_id"] as? String == "init" {
                plan = (value["account"] as? [String: Any])?["subscriptionType"] as? String
                connection.send(["type": "control_request", "request_id": "usage",
                                 "request": ["subtype": "get_usage", "skipBehaviors": true]])
            } else if response["request_id"] as? String == "usage" {
                result = parseClaude(value, plan: plan)
                return true
            }
            return false
        }
        return (result, result != nil ? "" : finished ? failure : "Claude usage timed out")
    }

    private static func codex(_ profile: AccountProfile) -> (ProviderUsage?, String) {
        guard let binary = binary("codex") else { return (nil, "Codex CLI unavailable") }
        var result: ProviderUsage?
        var plan: String?
        let probe = QuotaProbe()
        let finished = probe.run(executable: binary, arguments: ["app-server", "--stdio"],
            environment: environment(profile), initial: [
                "jsonrpc": "2.0", "id": 1, "method": "initialize",
                "params": ["clientInfo": ["name": "usage-bar", "version": "1"], "capabilities": NSNull()]
            ]) { message, connection in
                guard let id = (message["id"] as? NSNumber)?.intValue else { return false }
                if id == 1 {
                    connection.send(["jsonrpc": "2.0", "id": 2, "method": "account/read", "params": [:]])
                } else if id == 2 {
                    let value = message["result"] as? [String: Any]
                    let account = value?["account"] as? [String: Any]
                    plan = account?["planType"] as? String
                    connection.send(["jsonrpc": "2.0", "id": 3, "method": "account/rateLimits/read"])
                } else if id == 3 {
                    result = UsageAPI.parseCodexRateLimits(message)
                    if var usage = result {
                        let value = message["result"] as? [String: Any]
                        let limits = value?["rateLimits"] as? [String: Any]
                        let kind = limits?["planType"] as? String ?? plan
                        usage.plan = kind.map {
                            $0.lowercased().contains("business") ? "Business"
                                : $0.replacingOccurrences(of: "_", with: " ").capitalized
                        }
                        usage.resetCredits = (value?["rateLimitResetCredits"] as? [String: Any])?["availableCount"] as? Int
                        result = usage
                    }
                    return true
                }
                return false
            }
        return (result, result != nil ? "" : finished ? "Codex usage unavailable" : "Codex usage timed out")
    }
}
