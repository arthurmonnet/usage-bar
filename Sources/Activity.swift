import Foundation

// Only token metadata is retained. Prompts, responses and credentials never enter this index.
enum ActivityPeriod: String, CaseIterable {
    case day = "D", week = "W", month = "M"
    var title: String { self == .day ? "Today" : self == .week ? "Last 7 days" : "Last 30 days" }
    var days: Int { self == .day ? 1 : self == .week ? 7 : 30 }
    func start(now: Date, calendar: Calendar = .current) -> Date {
        let today = calendar.startOfDay(for: now)
        // Today plus the previous 6/29 local calendar days, including DST transitions.
        return calendar.date(byAdding: .day, value: 1 - days, to: today)!
    }
}

struct ActivityRecord: Codable {
    var id: String
    var timestamp: Double
    var provider: Provider
    var model: String
    var input: Int64
    var cached: Int64
    var write: Int64
    var writeLong: Int64
    var output: Int64
    var speed: String = "standard"
    var geo: String = "global"
    var accountID: String? = nil
    var tokens: Int64 { input + cached + write + writeLong + output }
}

struct ActivityTotal {
    var tokens: Int64 = 0
    var cost: Double = 0
    var unpricedTokens: Int64 = 0
    var unknownModels: Set<String> = []
    mutating func add(_ other: ActivityTotal) {
        tokens += other.tokens; cost += other.cost; unpricedTokens += other.unpricedTokens
        unknownModels.formUnion(other.unknownModels)
    }
    var tokenText: String {
        let number = Double(tokens)
        if number >= 1_000_000_000 { return String(format: "%.1fB", number / 1_000_000_000) }
        if number >= 1_000_000 { return String(format: "%.1fM", number / 1_000_000) }
        if number >= 1_000 { return String(format: "%.1fK", number / 1_000) }
        return "\(tokens)"
    }
    var costText: String {
        if unpricedTokens == tokens && tokens > 0 { return "Price unavailable" }
        return (unpricedTokens > 0 ? "≥" : "") + String(format: "$%.2f est.", cost)
    }
    var help: String {
        var text = "Local activity · input, output, and cache tokens. Estimated API equivalent in USD, not your subscription bill. GPT-6.2 rates checked Nov 20, 2026; Fable/Mythos 5 and 5.2 rates checked Nov 9, 2026; other rates checked Nov 4, 2026."
        if !unknownModels.isEmpty {
            text += " No published rate for: " + unknownModels.sorted().joined(separator: ", ") + ". Their tokens are counted; the displayed cost covers priced tokens only."
        }
        return text
    }
}

/// Published first-party rates per million tokens.
/// References and estimation assumptions are documented in ACTIVITY.md.
enum ActivityPricing {
    private static let ultrafastPromotionEnd = ISO8601DateFormatter().date(from: "2027-03-01T00:00:00-08:00")!

    static func cost(_ r: ActivityRecord, asOf: Date = Date()) -> Double? {
        let model = r.model.lowercased().components(separatedBy: "[")[0]
            .replacingOccurrences(of: "-[0-9]{8}$", with: "", options: .regularExpression)
        var rates: (Double, Double, Double, Double, Double)?
        switch model {
        case "claude-opus-5-5": rates = (4, 20, 0.2, 5, 8)
        case "claude-sonnet-5-5": rates = (2, 10, 0.1, 2.5, 4)
        case "claude-haiku-5-5":
            rates = r.input + r.cached + r.write + r.writeLong > 100_000
                ? (0.5, 2.5, 0.05, 0.625, 1) : (0.1, 0.5, 0.01, 0.125, 0.2)
        case "claude-fable-5", "claude-mythos-5":
            rates = (10, 50, 1, 12.5, 20)
        case "claude-fable-5-1", "claude-mythos-5-1":
            rates = (10, 50, 0.25, 12.5, 20)
        case "claude-fable-5-2", "claude-mythos-5-2", "claude-fable-5-2-fast", "claude-mythos-5-2-fast":
            rates = (8, 40, 0.2, 10, 16)
        case "claude-opus-4-5", "claude-opus-4-6", "claude-opus-4-7", "claude-opus-4-8", "claude-opus-5":
            rates = (5, 25, 0.5, 6.25, 10)
        case "claude-sonnet-4", "claude-sonnet-4-5", "claude-sonnet-4-6": rates = (3, 15, 0.3, 3.75, 6)
        case "claude-sonnet-5": rates = (2, 10, 0.2, 2.5, 4)
        case "claude-haiku-4-5": rates = (1, 5, 0.1, 1.25, 2)
        case "gpt-6.2-astra": rates = (8, 40, 0.4, 10, 20)
        case "gpt-6.2-sol", "gpt-6.1-sol": rates = (2, 10, 0.1, 2.5, 5)
        case "gpt-6.1-terra": rates = (1, 5, 0.05, 1.25, 2.5)
        case "gpt-6-astra": rates = (10, 50, 1, 12.5, 25)
        case "gpt-6-luna": rates = (0.1, 0.5, 0.01, 0.125, 0.25)
        case "gpt-5.6-luna": rates = (0.2, 1.2, 0.02, 0.25, 0.5)
        case "gpt-5.6-terra": rates = (2, 12, 0.2, 2.5, 5)
        case "gpt-5.6-sol": rates = (4, 20, 0.4, 5, 10)
        case "gpt-5.3-codex": rates = (1.75, 14, 0.175, 2.1875, 4.375)
        default: return nil
        }
        guard let rate = rates else { return nil }
        // Standard API-equivalent pricing. Known speed and geographic premiums are applied.
        var multiplier = r.geo == "us" ? 1.1 : 1.0
        let fastModel = model == "claude-fable-5-2-fast" || model == "claude-mythos-5-2-fast"
        if r.speed == "fast" || r.speed == "priority" || fastModel { multiplier *= 2 }
        if r.speed == "ultrafast" {
            let promotionalRate = (model == "gpt-6.2-sol" || model == "gpt-6.2-astra") && asOf < ultrafastPromotionEnd
            multiplier *= promotionalRate ? 3 : 6
        }
        let longContext = r.provider == .codex && model != "gpt-5.3-codex"
            && r.input + r.cached + r.write + r.writeLong > 272_000
        let inputMultiple = longContext ? 2.0 : 1.0
        let outputMultiple = longContext ? 1.5 : 1.0
        let result = (Double(r.input) * rate.0 + Double(r.cached) * rate.2
            + Double(r.write) * rate.3 + Double(r.writeLong) * rate.4) * inputMultiple
            + Double(r.output) * rate.1 * outputMultiple
        return result / 1_000_000 * multiplier
    }
}

struct ActivityBucket: Identifiable {
    let start: Date
    var id: Date { start }
    var providers: [Provider: ActivityTotal] = [:]
    var accounts: [String: ActivityTotal] = [:]
    var unassigned = ActivityTotal()

    func total(_ provider: Provider?) -> ActivityTotal {
        if let provider { return providers[provider] ?? ActivityTotal() }
        return providers.values.reduce(into: ActivityTotal()) { $0.add($1) }
    }
}

struct ActivityWindow {
    let period: ActivityPeriod
    let offset: Int
    let start: Date
    let lastDay: Date
    let calendar: Calendar
    let buckets: [ActivityBucket]
    let hasEarlierPeriod: Bool

    var title: String {
        if offset == 0 { return period.title }
        var style = Date.FormatStyle().month(.abbreviated).day().locale(Locale(identifier: "en_US"))
        style.timeZone = calendar.timeZone
        if period == .day { return start.formatted(style) }
        if calendar.isDate(start, equalTo: lastDay, toGranularity: .month) {
            return start.formatted(style) + "–" + String(calendar.component(.day, from: lastDay))
        }
        return start.formatted(style) + " – " + lastDay.formatted(style)
    }

    func total(_ provider: Provider?) -> ActivityTotal {
        buckets.reduce(into: ActivityTotal()) { $0.add($1.total(provider)) }
    }

    func total(accountID: String) -> ActivityTotal {
        buckets.reduce(into: ActivityTotal()) { $0.add($1.accounts[accountID] ?? ActivityTotal()) }
    }

    var unassigned: ActivityTotal {
        buckets.reduce(into: ActivityTotal()) { $0.add($1.unassigned) }
    }
}

struct ActivitySnapshot {
    static let historyDays = 90
    let now: Date
    let calendar: Calendar
    private var hours: [Date: ActivityBucket] = [:]
    var issues = 0
    var bytesRead: UInt64 = 0
    var filesRead = 0

    static func historyStart(now: Date, calendar: Calendar) -> Date {
        calendar.date(byAdding: .day, value: 1 - historyDays, to: calendar.startOfDay(for: now))!
    }

    func total(_ provider: Provider?, period: ActivityPeriod) -> ActivityTotal {
        window(period).total(provider)
    }

    func window(_ period: ActivityPeriod, offset: Int = 0) -> ActivityWindow {
        let start = calendar.date(byAdding: .day, value: -period.days * offset,
                                  to: period.start(now: now, calendar: calendar))!
        let lastDay = calendar.date(byAdding: .day, value: period.days - 1, to: start)!
        let earliest = Self.historyStart(now: now, calendar: calendar)
        let previous = calendar.date(byAdding: .day, value: -period.days, to: start)!
        var buckets: [ActivityBucket] = []
        for day in 0..<period.days {
            let date = calendar.date(byAdding: .day, value: day, to: start)!
            let next = calendar.date(byAdding: .day, value: 1, to: date)!
            var bucket = ActivityBucket(start: date)
            var hour = date
            while hour < next {
                let entry = hours[hour] ?? ActivityBucket(start: hour)
                if period == .day {
                    buckets.append(entry)
                } else {
                    for (provider, total) in entry.providers {
                        bucket.providers[provider, default: ActivityTotal()].add(total)
                    }
                    for (account, total) in entry.accounts {
                        bucket.accounts[account, default: ActivityTotal()].add(total)
                    }
                    bucket.unassigned.add(entry.unassigned)
                }
                hour = hour.addingTimeInterval(3600)
            }
            if period != .day { buckets.append(bucket) }
        }
        return ActivityWindow(period: period, offset: offset, start: start, lastDay: lastDay,
                              calendar: calendar, buckets: buckets, hasEarlierPeriod: previous >= earliest)
    }

    static func aggregate(_ records: [ActivityRecord], now: Date, calendar: Calendar = .current,
                          fallbackAccounts: [Provider: String] = [:]) -> ActivitySnapshot {
        var result = ActivitySnapshot(now: now, calendar: calendar)
        var seen = Set<String>()
        // A legacy anonymous copy carries no evidence against an identified copy.
        // Only conflicting known identities make a response unassigned.
        var owners: [String: Set<String>] = [:]
        for record in records {
            guard let owner = record.accountID, !owner.isEmpty else { continue }
            owners[record.id, default: []].insert(owner)
        }
        let earliest = historyStart(now: now, calendar: calendar).timeIntervalSince1970
        for record in records where record.timestamp >= earliest && record.timestamp <= now.timeIntervalSince1970 {
            guard seen.insert(record.id).inserted else { continue }
            let cost = ActivityPricing.cost(record, asOf: now)
            let value = ActivityTotal(tokens: record.tokens, cost: cost ?? 0,
                unpricedTokens: cost == nil ? record.tokens : 0,
                unknownModels: cost == nil ? [record.model] : [])
            let date = Date(timeIntervalSince1970: record.timestamp)
            let day = calendar.startOfDay(for: date)
            let hour = day.addingTimeInterval(floor(date.timeIntervalSince(day) / 3600) * 3600)
            result.hours[hour, default: ActivityBucket(start: hour)]
                .providers[record.provider, default: ActivityTotal()].add(value)
            if let knownOwners = owners[record.id], knownOwners.count == 1, let account = knownOwners.first {
                result.hours[hour]!.accounts[account, default: ActivityTotal()].add(value)
            } else if let account = fallbackAccounts[record.provider] {
                result.hours[hour]!.accounts[account, default: ActivityTotal()].add(value)
            } else {
                result.hours[hour]!.unassigned.add(value)
            }
        }
        return result
    }
}

struct ActivityParserState: Codable {
    var model = "unknown"
    var speed = "standard"
    var lastCumulative: Int64?
    var lastLegacySignature: String?
    var pendingCanonical = false
    var sawMeta = false
    var forkAnchor: Double?
    var ownerAccountID: String?
}

enum ActivityParser {
    private static let iso = ISO8601DateFormatter()
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    static func date(_ value: Any?) -> Double? {
        guard let text = value as? String else { return nil }
        return (fractional.date(from: text) ?? iso.date(from: text))?.timeIntervalSince1970
    }
    static func count(_ json: [String: Any], _ key: String) -> Int64 {
        guard let number = json[key] as? NSNumber, number.doubleValue.isFinite, number.doubleValue >= 0,
              number.doubleValue <= 1e15, number.doubleValue.rounded(.down) == number.doubleValue else { return 0 }
        return number.int64Value
    }
    static func parse(_ line: Data, provider: Provider, state: inout ActivityParserState,
                      fallbackID: String) -> [ActivityRecord] {
        guard let j = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return [] }
        let kind = j["type"] as? String ?? ""
        if provider == .claude {
            guard kind == "assistant", let message = j["message"] as? [String: Any],
                  let usage = message["usage"] as? [String: Any],
                  let model = message["model"] as? String, !model.isEmpty, model != "<synthetic>",
                  let timestamp = date(j["timestamp"]) else { return [] }
            let messageID = message["id"] as? String ?? ""
            let requestID = j["requestId"] as? String ?? ""
            let id = messageID.isEmpty && requestID.isEmpty ? fallbackID : "claude:\(messageID):\(requestID)"
            func record(_ usage: [String: Any], model: String, id: String) -> ActivityRecord {
                let creation = usage["cache_creation"] as? [String: Any] ?? [:]
                let writes = count(usage, "cache_creation_input_tokens")
                let long = min(writes, count(creation, "ephemeral_1h_input_tokens"))
                return ActivityRecord(id: id, timestamp: timestamp, provider: .claude, model: model,
                    input: count(usage, "input_tokens"), cached: count(usage, "cache_read_input_tokens"),
                    write: writes - long, writeLong: long, output: count(usage, "output_tokens"),
                    speed: (j["message"] as? [String: Any]).flatMap { $0["usage"] as? [String: Any] }?["speed"] as? String ?? "standard",
                    geo: usage["inference_geo"] as? String ?? "global")
            }
            var records = [record(usage, model: model, id: id)]
            for (index, advisor) in ((usage["iterations"] as? [[String: Any]]) ?? []).enumerated()
                where advisor["type"] as? String == "advisor_message" {
                if let model = advisor["model"] as? String, model != "<synthetic>" {
                    records.append(record(advisor, model: model, id: id + ":advisor:\(index)"))
                }
            }
            return records.filter { $0.tokens > 0 }
        }
        guard provider == .codex, let payload = j["payload"] as? [String: Any] else { return [] }
        if kind == "session_meta", !state.sawMeta {
            state.sawMeta = true
            state.ownerAccountID = payload["creator_account_id"] as? String
            let source = payload["source"] as? [String: Any]
            let subagent = source?["subagent"] as? [String: Any]
            let spawn = subagent?["thread_spawn"] as? [String: Any]
            if payload["forked_from_id"] is String || spawn?["parent_thread_id"] is String {
                state.forkAnchor = date(j["timestamp"])
            }
        }
        if kind == "turn_context", let model = payload["model"] as? String { state.model = model }
        if payload["type"] as? String == "thread_settings_applied",
           let settings = payload["thread_settings"] as? [String: Any] {
            // Settings can precede the first turn_context and its first usage record.
            if let model = settings["model"] as? String, !model.isEmpty { state.model = model }
            state.speed = settings["service_tier"] as? String ?? "standard"
        }
        let canonical = kind == "token_usage_record"
        let legacy = payload["type"] as? String == "token_count"
        guard canonical || legacy, let timestamp = date(j["timestamp"]) else { return [] }
        if let anchor = state.forkAnchor {
            if timestamp - anchor < 1 { state.forkAnchor = timestamp; return [] }
            state.forkAnchor = nil
        }
        let usage: [String: Any]
        var id = fallbackID
        if canonical {
            guard let u = payload["usage"] as? [String: Any] else { return [] }
            usage = u
            if let response = payload["response_id"] as? String { id = "codex:" + response }
            state.pendingCanonical = true
        } else {
            guard let info = payload["info"] as? [String: Any], let u = info["last_token_usage"] as? [String: Any] else { return [] }
            let cumulative = (info["total_token_usage"] as? [String: Any]).map {
                count($0, "input_tokens") + count($0, "output_tokens")
            }
            let same = cumulative != nil && cumulative == state.lastCumulative
            state.lastCumulative = cumulative
            if state.pendingCanonical { state.pendingCanonical = false; return [] }
            if same { return [] }
            let signature = "\(timestamp):\(count(u, "input_tokens")):\(count(u, "output_tokens")):\(count(u, "cached_input_tokens"))"
            if signature == state.lastLegacySignature { return [] }
            state.lastLegacySignature = signature
            usage = u
        }
        let input = count(usage, "input_tokens"), cached = count(usage, "cached_input_tokens")
        let write = count(usage, "cache_write_input_tokens"), output = count(usage, "output_tokens")
        guard input >= cached + write, input + output > 0 else { return [] }
        return [ActivityRecord(id: id, timestamp: timestamp, provider: .codex, model: state.model,
            input: input - cached - write, cached: cached, write: write, writeLong: 0,
            output: output, speed: state.speed)]
    }
}

private struct ActivityFile: Codable {
    var inode: UInt64 = 0
    var offset: UInt64 = 0
    var size: UInt64 = 0
    var modified: Double = 0
    var indexedSince: Double?
    var guardBytes: Data = Data()
    var state = ActivityParserState()
    var records: [ActivityRecord] = []
    var ownerChecked: Bool?
    var profileID: String?
    var modelMetadataVersion: Int?
}
private struct ActivityCache: Codable {
    var version = 1
    var files: [String: ActivityFile] = [:]
}

/// Called only on the activity queue. Reads appended complete lines and persists a token-only index.
final class ActivityIndex {
    private var cache: ActivityCache
    private let cacheURL: URL
    private let roots: [(Provider, URL)]
    private let profiles: [AccountProfile]
    private let attributionStart: Date
    private let codexOwners: [String: String]
    init(cacheURL: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".usage-bar/activity-index.json"),
         roots: [(Provider, URL)]? = nil, workspaces: [UsageWorkspace]? = nil) {
        self.cacheURL = cacheURL
        let workspaces = workspaces ?? WorkspaceStore.workspaces()
        profiles = roots == nil ? workspaces.flatMap(\.profiles).filter {
            $0.provider == .claude || $0.provider == .codex
        } : []
        self.roots = roots ?? profiles.flatMap { profile -> [(Provider, URL)] in
            guard let path = profile.homePath else { return [] }
            let base = URL(fileURLWithPath: path)
            return profile.provider == .claude ? [(.claude, base.appendingPathComponent("projects"))]
                : [(.codex, base.appendingPathComponent("sessions")), (.codex, base.appendingPathComponent("archived_sessions"))]
        }
        let personalClaude = profiles.first { $0.id == "workspace:personal:claude" }?.homePath
        attributionStart = personalClaude.flatMap {
            (try? FileManager.default.attributesOfItem(atPath: $0)[.creationDate]) as? Date
        } ?? Date()
        var owners: [String: String] = [:]
        for profile in profiles where profile.provider == .codex {
            guard let path = profile.homePath,
                  let data = try? Data(contentsOf: URL(fileURLWithPath: path).appendingPathComponent("auth.json")),
                  let auth = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tokens = auth["tokens"] as? [String: Any],
                  let owner = tokens["account_id"] as? String else { continue }
            owners[owner] = profile.id
        }
        codexOwners = owners
        if let data = try? Data(contentsOf: cacheURL), let saved = try? JSONDecoder().decode(ActivityCache.self, from: data), saved.version == 1 {
            cache = saved
        } else { cache = ActivityCache() }
    }
    func scan(now: Date = Date(), calendar: Calendar = .current) -> ActivitySnapshot {
        let earliest = ActivitySnapshot.historyStart(now: now, calendar: calendar).timeIntervalSince1970
        var issues = 0, filesRead = 0
        var metadataChanged = false
        var bytesRead: UInt64 = 0
        let fm = FileManager.default
        for (provider, root) in roots {
            guard fm.fileExists(atPath: root.path) else { continue }
            guard let paths = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
                                            options: [.skipsHiddenFiles]) else { issues += 1; continue }
            for case let url as URL in paths where url.pathExtension == "jsonl" {
                guard let attributes = try? fm.attributesOfItem(atPath: url.path),
                      let size = attributes[.size] as? NSNumber,
                      let modified = attributes[.modificationDate] as? Date else { issues += 1; continue }
                let key = url.path
                if modified.timeIntervalSince1970 < earliest && cache.files[key] == nil { continue }
                let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
                var file = cache.files[key] ?? ActivityFile()
                // Older indexes retained a shorter window. Replay existing files once
                // to recover the expanded window; keep cached records for missing transcripts.
                let needsModelBackfill = provider == .codex && file.modelMetadataVersion != 1
                    && file.records.contains { $0.model == "unknown" }
                let needsBackfill = file.indexedSince == nil || file.indexedSince! > earliest || needsModelBackfill
                if !needsBackfill && file.size == size.uint64Value && file.modified == modified.timeIntervalSince1970 && file.inode == inode { continue }
                do {
                    let handle = try FileHandle(forReadingFrom: url)
                    defer { try? handle.close() }
                    var resume = !needsBackfill && file.inode == inode && size.uint64Value >= file.offset
                    if resume && file.offset > 0 {
                        try handle.seek(toOffset: file.offset - UInt64(file.guardBytes.count))
                        resume = try handle.read(upToCount: file.guardBytes.count) == file.guardBytes
                    }
                    if !resume { file = ActivityFile() }
                    try handle.seek(toOffset: file.offset)
                    var pending = Data()
                    var position = file.offset
                    let markers = (provider == .claude ? ["\"usage\""] : ["\"turn_context\"", "\"token_usage_record\"", "\"token_count\"", "\"session_meta\"", "\"thread_settings_applied\""]).map { Data($0.utf8) }
                    while let chunk = try handle.read(upToCount: 262_144), !chunk.isEmpty {
                        bytesRead += UInt64(chunk.count); pending.append(chunk)
                        var start = pending.startIndex
                        while let newline = pending[start...].firstIndex(of: 10) {
                            let line = pending[start..<newline]
                            if markers.contains(where: { line.range(of: $0) != nil }) {
                                // JSONSerialization bridges the transcript to Foundation objects.
                                // Drain those temporaries before reading another large record.
                                let records = autoreleasepool {
                                    ActivityParser.parse(Data(line), provider: provider, state: &file.state,
                                        fallbackID: "\(provider.rawValue):\(key):\(position)")
                                }
                                file.records.append(contentsOf: records.filter { $0.timestamp >= earliest })
                            }
                            let consumed = newline - start + 1
                            position += UInt64(consumed); start = newline + 1
                        }
                        pending = Data(pending[start...])
                    }
                    file.indexedSince = earliest
                    if provider == .codex { file.modelMetadataVersion = 1 }
                    file.offset = position
                    file.size = size.uint64Value; file.modified = modified.timeIntervalSince1970; file.inode = inode
                    let guardLength = min(64, file.offset)
                    try handle.seek(toOffset: file.offset - guardLength)
                    file.guardBytes = try handle.read(upToCount: Int(guardLength)) ?? Data()
                    cache.files[key] = file; filesRead += 1
                } catch { issues += 1 }
            }
        }
        // Retain history if a transcript is archived or removed.
        // Prune outside the supported periods so the cache remains bounded.
        for key in Array(cache.files.keys) {
            cache.files[key]?.records.removeAll { $0.timestamp < earliest }
            if let since = cache.files[key]?.indexedSince {
                cache.files[key]?.indexedSince = max(since, earliest)
            }
            if let file = cache.files[key], file.records.isEmpty && file.modified < earliest { cache.files.removeValue(forKey: key) }
        }
        var records: [ActivityRecord] = []
        for key in cache.files.keys.sorted() {
            var file = cache.files[key]!
            let profile = profiles.first { profile in
                guard let home = profile.homePath else { return false }
                let root = URL(fileURLWithPath: home).resolvingSymlinksInPath().standardizedFileURL.path
                let fileURL = URL(fileURLWithPath: key)
                let path = fileURL.deletingLastPathComponent().resolvingSymlinksInPath()
                    .appendingPathComponent(fileURL.lastPathComponent).standardizedFileURL.path
                return path.hasPrefix(root + "/")
            } ?? profiles.first { $0.id == file.profileID }
            if let profile, file.profileID != profile.id {
                file.profileID = profile.id
                metadataChanged = true
            }
            if profile?.provider == .codex && file.ownerChecked != true {
                // Old indexes predate account metadata. Read only the header instead of
                // replaying the entire transcript, preserving deleted-file consumption.
                if file.state.ownerAccountID == nil,
                   let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: key)) {
                    let data = try? handle.read(upToCount: 1_048_576)
                    try? handle.close()
                    if let line = data?.split(separator: 10).first,
                       let header = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                       header["type"] as? String == "session_meta" {
                        file.state.ownerAccountID = (header["payload"] as? [String: Any])?["creator_account_id"] as? String
                    }
                }
                file.ownerChecked = true
                cache.files[key] = file
                metadataChanged = true
            }
            cache.files[key] = file
            for var record in file.records {
                if let profile {
                    if let owner = file.state.ownerAccountID, profile.provider == .codex {
                        record.accountID = codexOwners[owner]
                    } else if record.timestamp >= attributionStart.timeIntervalSince1970 {
                        record.accountID = profile.id
                    }
                }
                records.append(record)
            }
        }
        // Personal is the user's chosen fallback for activity without a unique known owner.
        let fallbackAccounts = Dictionary(uniqueKeysWithValues: profiles.filter {
            $0.id == "workspace:personal:\($0.provider.rawValue)"
        }.map { ($0.provider, $0.id) })
        var result = ActivitySnapshot.aggregate(records, now: now, calendar: calendar, fallbackAccounts: fallbackAccounts)
        result.issues = issues; result.bytesRead = bytesRead; result.filesRead = filesRead
        if filesRead > 0 || metadataChanged {
            do {
                try fm.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let data = try JSONEncoder().encode(cache)
                try data.write(to: cacheURL, options: .atomic)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cacheURL.path)
            } catch { result.issues += 1 }
        }
        return result
    }
}
