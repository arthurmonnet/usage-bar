import CryptoKit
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
        var text = "Local activity · input, output, and cache tokens. Estimated API equivalent in USD, not your subscription bill. Bundled rates checked Nov 2026; newer models use LiteLLM's community price list, checked hourly."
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

    static let haikuLongContext: Int64 = 100_000
    static let openAILongContext: Int64 = 272_000
    /// Per-request context sizes at which a bundled rate changes. Folded history keeps each response's tier.
    static let contextThresholds = [haikuLongContext, openAILongContext]

    static func contextTier(_ r: ActivityRecord) -> UInt8 {
        let context = r.input + r.cached + r.write + r.writeLong
        return UInt8(contextThresholds.filter { context > $0 }.count)
    }

    /// `tier` prices a folded total, whose summed tokens span many requests, at its requests' context tier.
    /// Fallback for models the table below doesn't list. Tests swap in their own.
    static var communityPrices = CommunityPrices.shared

    static func cost(_ r: ActivityRecord, asOf: Date = Date(), tier: UInt8? = nil) -> Double? {
        let context = tier.map { $0 == 0 ? 0 : contextThresholds[min(Int($0), contextThresholds.count) - 1] + 1 }
            ?? r.input + r.cached + r.write + r.writeLong
        let model = r.model.lowercased().components(separatedBy: "[")[0]
            .replacingOccurrences(of: "-[0-9]{8}$", with: "", options: .regularExpression)
        var rates: (Double, Double, Double, Double, Double)?
        switch model {
        case "claude-opus-5-5": rates = (4, 20, 0.2, 5, 8)
        case "claude-sonnet-5-5": rates = (2, 10, 0.1, 2.5, 4)
        case "claude-haiku-5-5":
            rates = context > haikuLongContext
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
        default: break
        }
        // Models not bundled yet: the community list, whose rates already include long-context tiers.
        var community = false
        if rates == nil {
            let base = model.hasSuffix("-fast") ? String(model.dropLast(5)) : model
            rates = communityPrices.rates(for: model, context: context) ?? communityPrices.rates(for: base, context: context)
            community = rates != nil
        }
        guard let rate = rates else { return nil }
        // Standard API-equivalent pricing. Known speed and geographic premiums are applied.
        var multiplier = r.geo == "us" ? 1.1 : 1.0
        let fastModel = model.hasSuffix("-fast")
        if r.speed == "fast" || r.speed == "priority" || fastModel { multiplier *= 2 }
        if r.speed == "ultrafast" {
            let promotionalRate = (model == "gpt-6.2-sol" || model == "gpt-6.2-astra") && asOf < ultrafastPromotionEnd
            multiplier *= promotionalRate ? 3 : 6
        }
        let longContext = !community && r.provider == .codex && model != "gpt-5.3-codex"
            && context > openAILongContext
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

    static func aggregate(_ records: [ActivityRecord], folded: [ActivityFoldedKey: ActivityTokens] = [:],
                          now: Date, calendar: Calendar = .current,
                          fallbackAccounts: [Provider: String] = [:]) -> ActivitySnapshot {
        var result = ActivitySnapshot(now: now, calendar: calendar)
        func add(_ record: ActivityRecord, owner: String?, cost: Double?) {
            let value = ActivityTotal(tokens: record.tokens, cost: cost ?? 0,
                unpricedTokens: cost == nil ? record.tokens : 0,
                unknownModels: cost == nil ? [record.model] : [])
            let date = Date(timeIntervalSince1970: record.timestamp)
            let day = calendar.startOfDay(for: date)
            let hour = day.addingTimeInterval(floor(date.timeIntervalSince(day) / 3600) * 3600)
            result.hours[hour, default: ActivityBucket(start: hour)]
                .providers[record.provider, default: ActivityTotal()].add(value)
            if let account = owner ?? fallbackAccounts[record.provider] {
                result.hours[hour]!.accounts[account, default: ActivityTotal()].add(value)
            } else {
                result.hours[hour]!.unassigned.add(value)
            }
        }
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
            let known = owners[record.id]
            add(record, owner: known?.count == 1 ? known!.first : nil, cost: ActivityPricing.cost(record, asOf: now))
        }
        // Folded totals are already deduplicated. Their slots never straddle a local hour,
        // so they land in the same buckets as the responses they replace.
        for (key, tokens) in folded {
            let timestamp = Double(key.slot) * ActivityFoldedKey.slotLength
            guard timestamp >= earliest && timestamp <= now.timeIntervalSince1970 else { continue }
            let record = ActivityRecord(id: "", timestamp: timestamp, provider: key.provider, model: key.model,
                input: tokens.input, cached: tokens.cached, write: tokens.write, writeLong: tokens.writeLong,
                output: tokens.output, speed: key.speed, geo: key.geo)
            add(record, owner: key.owner, cost: ActivityPricing.cost(record, asOf: now, tier: key.tier))
        }
        return result
    }
}

/// Responses older than `ActivityIndex.defaultFoldAge` are summed per UTC 15-minute slot.
/// Every time zone offset is a multiple of 15 minutes, so a slot never crosses a local hour or midnight.
struct ActivityFoldedKey: Hashable {
    static let slotLength: Double = 900
    var slot: Int32
    var provider: Provider
    var model: String
    var speed: String
    var geo: String
    var tier: UInt8
    /// The response's unique known account when it was folded; nil uses the provider's fallback.
    var owner: String?
}

struct ActivityTokens: Equatable {
    var input: Int64 = 0, cached: Int64 = 0, write: Int64 = 0, writeLong: Int64 = 0, output: Int64 = 0
    mutating func add(_ r: ActivityRecord) {
        input += r.input; cached += r.cached; write += r.write; writeLong += r.writeLong; output += r.output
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

private struct ActivityFile {
    var inode: UInt64 = 0
    var offset: UInt64 = 0
    var size: UInt64 = 0
    var modified: Double = 0
    var indexedSince: Double?
    /// Digest of the bytes just before `offset`, to detect a replaced or rewritten log.
    var guardLength = 0
    var guardDigest: UInt64 = 0
    var state = ActivityParserState()
    /// Responses newer than the fold age. Older ones live in `ActivityCache.folded`.
    var records: [ActivityRecord] = []
    var ownerChecked: Bool?
    var profileID: String?
    var modelMetadataVersion: Int?
}

private struct ActivityCache {
    var files: [String: ActivityFile] = [:]
    var folded: [ActivityFoldedKey: ActivityTokens] = [:]
    /// Response-ID digest → UTC day, so later copies of a folded response are not counted again.
    var foldedKeys: [UInt64: Int32] = [:]
}

/// The JSON index written before folding (version 1). Read once to migrate, then removed.
private struct LegacyActivityCache: Decodable {
    struct File: Decodable {
        var inode: UInt64 = 0
        var offset: UInt64 = 0
        var size: UInt64 = 0
        var modified: Double = 0
        var indexedSince: Double?
        var guardBytes = Data()
        var state = ActivityParserState()
        var records: [ActivityRecord] = []
        var ownerChecked: Bool?
        var profileID: String?
        var modelMetadataVersion: Int?
    }
    var version: Int
    var files: [String: File]
}

enum ActivityDigest {
    /// Stable across launches, unlike `Hasher`. 64 bits keep collisions negligible at this scale.
    static func of<D: DataProtocol>(_ data: D) -> UInt64 {
        SHA256.hash(data: data).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
    }
    static func of(id: String) -> UInt64 { of(Data(id.utf8)) }
}

/// Compact binary index: a string table, then fixed-width little-endian fields.
private enum ActivityStore {
    static let magic = Data("UBAI".utf8)
    static let version: UInt32 = 2
    struct Malformed: Error {}

    struct Writer {
        var body = Data()
        var strings: [String] = []
        var stringIndex: [String: UInt32] = [:]
        mutating func int<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { body.append(contentsOf: $0) } }
        mutating func double(_ value: Double) { int(value.bitPattern) }
        mutating func bool(_ value: Bool) { int(UInt8(value ? 1 : 0)) }
        mutating func string(_ value: String) {
            if let index = stringIndex[value] { int(index); return }
            let index = UInt32(strings.count)
            strings.append(value); stringIndex[value] = index; int(index)
        }
        mutating func optional<T>(_ value: T?, _ write: (inout Writer, T) -> Void) {
            bool(value != nil)
            if let value { write(&self, value) }
        }
        func finish() -> Data {
            var header = Writer()
            header.body.append(magic); header.int(version); header.int(UInt32(strings.count))
            for value in strings {
                let bytes = Data(value.utf8)
                header.int(UInt32(bytes.count)); header.body.append(bytes)
            }
            return header.body + body
        }
    }

    struct Reader {
        let data: Data
        var position: Int
        var strings: [String] = []
        init(_ data: Data) throws {
            self.data = data; position = data.startIndex
            guard data.count >= 8, data.prefix(4) == magic else { throw Malformed() }
            position += 4
            guard try int(UInt32.self) == version else { throw Malformed() }
            let count = Int(try int(UInt32.self))
            strings.reserveCapacity(count)
            for _ in 0..<count {
                let length = Int(try int(UInt32.self))
                guard length <= data.endIndex - position,
                      let value = String(data: data[position..<position + length], encoding: .utf8) else { throw Malformed() }
                strings.append(value); position += length
            }
        }
        mutating func int<T: FixedWidthInteger>(_: T.Type) throws -> T {
            let size = MemoryLayout<T>.size
            guard size <= data.endIndex - position else { throw Malformed() }
            let value = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: position - data.startIndex, as: T.self) }
            position += size
            return T(littleEndian: value)
        }
        mutating func double() throws -> Double { Double(bitPattern: try int(UInt64.self)) }
        mutating func bool() throws -> Bool { try int(UInt8.self) != 0 }
        mutating func string() throws -> String {
            let index = Int(try int(UInt32.self))
            guard index < strings.count else { throw Malformed() }
            return strings[index]
        }
        mutating func optional<T>(_ read: (inout Reader) throws -> T) throws -> T? {
            try bool() ? try read(&self) : nil
        }
        mutating func provider() throws -> Provider {
            guard let value = Provider(rawValue: try string()) else { throw Malformed() }
            return value
        }
    }

    static func encode(_ cache: ActivityCache) -> Data {
        var w = Writer()
        w.int(UInt32(cache.files.count))
        for (key, file) in cache.files.sorted(by: { $0.key < $1.key }) {
            w.string(key)
            w.int(file.inode); w.int(file.offset); w.int(file.size); w.double(file.modified)
            w.optional(file.indexedSince) { $0.double($1) }
            w.int(UInt8(file.guardLength)); w.int(file.guardDigest)
            let state = file.state
            w.string(state.model); w.string(state.speed)
            w.optional(state.lastCumulative) { $0.int($1) }
            w.optional(state.lastLegacySignature) { $0.string($1) }
            w.bool(state.pendingCanonical); w.bool(state.sawMeta)
            w.optional(state.forkAnchor) { $0.double($1) }
            w.optional(state.ownerAccountID) { $0.string($1) }
            w.optional(file.ownerChecked) { $0.bool($1) }
            w.optional(file.profileID) { $0.string($1) }
            w.optional(file.modelMetadataVersion) { $0.int(Int64($1)) }
            w.int(UInt32(file.records.count))
            for r in file.records {
                w.string(r.id); w.double(r.timestamp); w.string(r.provider.rawValue); w.string(r.model)
                w.int(r.input); w.int(r.cached); w.int(r.write); w.int(r.writeLong); w.int(r.output)
                w.string(r.speed); w.string(r.geo)
            }
        }
        w.int(UInt32(cache.folded.count))
        for (key, tokens) in cache.folded {
            w.int(key.slot); w.string(key.provider.rawValue); w.string(key.model); w.string(key.speed)
            w.string(key.geo); w.int(key.tier); w.optional(key.owner) { $0.string($1) }
            w.int(tokens.input); w.int(tokens.cached); w.int(tokens.write); w.int(tokens.writeLong); w.int(tokens.output)
        }
        w.int(UInt32(cache.foldedKeys.count))
        for (digest, day) in cache.foldedKeys { w.int(digest); w.int(day) }
        return w.finish()
    }

    static func decode(_ data: Data) throws -> ActivityCache {
        var r = try Reader(data)
        var cache = ActivityCache()
        let fileCount = Int(try r.int(UInt32.self))
        cache.files.reserveCapacity(fileCount)
        for _ in 0..<fileCount {
            let key = try r.string()
            var file = ActivityFile()
            file.inode = try r.int(UInt64.self); file.offset = try r.int(UInt64.self)
            file.size = try r.int(UInt64.self); file.modified = try r.double()
            file.indexedSince = try r.optional { try $0.double() }
            file.guardLength = Int(try r.int(UInt8.self)); file.guardDigest = try r.int(UInt64.self)
            file.state.model = try r.string(); file.state.speed = try r.string()
            file.state.lastCumulative = try r.optional { try $0.int(Int64.self) }
            file.state.lastLegacySignature = try r.optional { try $0.string() }
            file.state.pendingCanonical = try r.bool(); file.state.sawMeta = try r.bool()
            file.state.forkAnchor = try r.optional { try $0.double() }
            file.state.ownerAccountID = try r.optional { try $0.string() }
            file.ownerChecked = try r.optional { try $0.bool() }
            file.profileID = try r.optional { try $0.string() }
            file.modelMetadataVersion = try r.optional { Int(try $0.int(Int64.self)) }
            let recordCount = Int(try r.int(UInt32.self))
            file.records.reserveCapacity(recordCount)
            for _ in 0..<recordCount {
                let id = try r.string(), timestamp = try r.double(), provider = try r.provider(), model = try r.string()
                let input = try r.int(Int64.self), cached = try r.int(Int64.self), write = try r.int(Int64.self)
                let writeLong = try r.int(Int64.self), output = try r.int(Int64.self)
                file.records.append(ActivityRecord(id: id, timestamp: timestamp, provider: provider, model: model,
                    input: input, cached: cached, write: write, writeLong: writeLong, output: output,
                    speed: try r.string(), geo: try r.string()))
            }
            cache.files[key] = file
        }
        let foldedCount = Int(try r.int(UInt32.self))
        cache.folded.reserveCapacity(foldedCount)
        for _ in 0..<foldedCount {
            let key = ActivityFoldedKey(slot: try r.int(Int32.self), provider: try r.provider(), model: try r.string(),
                speed: try r.string(), geo: try r.string(), tier: try r.int(UInt8.self), owner: try r.optional { try $0.string() })
            cache.folded[key] = ActivityTokens(input: try r.int(Int64.self), cached: try r.int(Int64.self),
                write: try r.int(Int64.self), writeLong: try r.int(Int64.self), output: try r.int(Int64.self))
        }
        let keyCount = Int(try r.int(UInt32.self))
        cache.foldedKeys.reserveCapacity(keyCount)
        for _ in 0..<keyCount { cache.foldedKeys[try r.int(UInt64.self)] = try r.int(Int32.self) }
        guard r.position == data.endIndex else { throw Malformed() }
        return cache
    }

    static func migrate(_ legacy: LegacyActivityCache) -> ActivityCache {
        var cache = ActivityCache()
        cache.files.reserveCapacity(legacy.files.count)
        for (key, old) in legacy.files {
            cache.files[key] = ActivityFile(inode: old.inode, offset: old.offset, size: old.size, modified: old.modified,
                indexedSince: old.indexedSince, guardLength: old.guardBytes.count,
                guardDigest: old.guardBytes.isEmpty ? 0 : ActivityDigest.of(old.guardBytes), state: old.state,
                records: old.records, ownerChecked: old.ownerChecked, profileID: old.profileID,
                modelMetadataVersion: old.modelMetadataVersion)
        }
        return cache
    }
}

/// Called only on the activity queue. Reads appended complete lines and persists a token-only index.
final class ActivityIndex {
    /// Responses older than this are folded: late copies, replays and owner changes no longer alter them.
    static let defaultFoldAge: TimeInterval = 2 * 86_400
    private let foldAge: TimeInterval
    private var cache: ActivityCache
    private let cacheURL: URL
    private let legacyURL: URL?
    private var needsSave = false
    private let roots: [(Provider, URL)]
    private let profiles: [AccountProfile]
    private let attributionStart: Date
    private let fallbackAccounts: [Provider: String]
    private let codexOwners: [String: String]
    static let defaultURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".usage-bar/activity-index.bin")
    static let defaultLegacyURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".usage-bar/activity-index.json")

    /// A custom `cacheURL` migrates only from an explicit `legacyURL`, never from the user's index.
    init(cacheURL: URL = ActivityIndex.defaultURL, legacyURL: URL? = nil,
         roots: [(Provider, URL)]? = nil, workspaces: [UsageWorkspace]? = nil,
         foldAge: TimeInterval = ActivityIndex.defaultFoldAge) {
        self.cacheURL = cacheURL
        self.foldAge = foldAge
        self.legacyURL = legacyURL ?? (cacheURL == Self.defaultURL ? Self.defaultLegacyURL : nil)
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
        // The user's chosen fallback group, else the accounts in the providers' default folders.
        let fallbackGroup = workspaces.first { $0.isActivityFallback }
        let fallbackProfiles = fallbackGroup?.profiles ?? profiles.filter(\.usesCurrentHome)
        var fallback: [Provider: String] = [:]
        for profile in fallbackProfiles where fallback[profile.provider] == nil { fallback[profile.provider] = profile.id }
        fallbackAccounts = fallback
        // Before the fallback group's Claude folder existed, its activity can't be told apart by folder.
        let fallbackClaude = fallbackGroup?.profiles.first { $0.provider == .claude }?.homePath
        attributionStart = fallbackClaude.flatMap {
            (try? FileManager.default.attributesOfItem(atPath: $0)[.creationDate]) as? Date
        } ?? (fallbackGroup == nil ? .distantPast : Date())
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
        if let data = try? Data(contentsOf: cacheURL), let saved = try? ActivityStore.decode(data) {
            cache = saved
        } else if let legacyURL = self.legacyURL, let migrated = autoreleasepool(invoking: { () -> ActivityCache? in
            // Mapped, so the large JSON is not left in malloc's cache after migration.
            guard let data = try? Data(contentsOf: legacyURL, options: .alwaysMapped),
                  let legacy = try? JSONDecoder().decode(LegacyActivityCache.self, from: data), legacy.version == 1 else { return nil }
            return ActivityStore.migrate(legacy)
        }) {
            // Keeps cached records for deleted transcripts. They are folded on the first scan.
            cache = migrated
            needsSave = true
        } else { cache = ActivityCache() }
        if let legacyURL = self.legacyURL, FileManager.default.fileExists(atPath: legacyURL.path) { needsSave = true }
    }

    /// Distinct responses kept only as folded totals.
    var foldedResponses: Int { cache.foldedKeys.count }

    private func isFolded(_ id: String) -> Bool {
        !cache.foldedKeys.isEmpty && cache.foldedKeys[ActivityDigest.of(id: id)] != nil
    }

    /// Moves responses whose counted copy is older than `before` into per-slot totals, using the
    /// same first-copy and owner rules as `ActivitySnapshot.aggregate`. Returns the folded IDs.
    private func fold(_ records: [ActivityRecord], before: Double, now: Double) -> Set<String> {
        var folding = Set<String>(), decided = Set<String>()
        for record in records where record.timestamp <= now {
            guard decided.insert(record.id).inserted, record.timestamp < before else { continue }
            folding.insert(record.id)
        }
        guard !folding.isEmpty else { return [] }
        var owners: [String: Set<String>] = [:]
        for record in records where folding.contains(record.id) {
            guard let owner = record.accountID, !owner.isEmpty else { continue }
            owners[record.id, default: []].insert(owner)
        }
        var done = Set<String>()
        for record in records where record.timestamp <= now && folding.contains(record.id) {
            guard done.insert(record.id).inserted else { continue }
            let known = owners[record.id]
            let key = ActivityFoldedKey(slot: Int32((record.timestamp / ActivityFoldedKey.slotLength).rounded(.down)),
                provider: record.provider, model: record.model, speed: record.speed, geo: record.geo,
                tier: ActivityPricing.contextTier(record), owner: known?.count == 1 ? known!.first : nil)
            cache.folded[key, default: ActivityTokens()].add(record)
            cache.foldedKeys[ActivityDigest.of(id: record.id)] = Int32((record.timestamp / 86_400).rounded(.down))
        }
        return folding
    }

    func scan(now: Date = Date(), calendar: Calendar = .current) -> ActivitySnapshot {
        let earliest = ActivitySnapshot.historyStart(now: now, calendar: calendar).timeIntervalSince1970
        var issues = 0, filesRead = 0
        var metadataChanged = needsSave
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
                        try handle.seek(toOffset: file.offset - UInt64(file.guardLength))
                        let tail = try handle.read(upToCount: file.guardLength) ?? Data()
                        resume = tail.count == file.guardLength && ActivityDigest.of(tail) == file.guardDigest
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
                                // A copy of an already folded response was counted when it was folded.
                                file.records.append(contentsOf: records.filter { $0.timestamp >= earliest && !isFolded($0.id) })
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
                    let tail = try handle.read(upToCount: Int(guardLength)) ?? Data()
                    file.guardLength = tail.count
                    file.guardDigest = tail.isEmpty ? 0 : ActivityDigest.of(tail)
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
        if cache.folded.keys.contains(where: { Double($0.slot) * ActivityFoldedKey.slotLength < earliest }) {
            cache.folded = cache.folded.filter { Double($0.key.slot) * ActivityFoldedKey.slotLength >= earliest }
            metadataChanged = true
        }
        // A spare day keeps the digests valid for every time zone's local midnight.
        let earliestDay = Int32((earliest / 86_400).rounded(.down)) - 1
        if cache.foldedKeys.values.contains(where: { $0 < earliestDay }) {
            cache.foldedKeys = cache.foldedKeys.filter { $0.value >= earliestDay }
            metadataChanged = true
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
        let folded = fold(records, before: now.timeIntervalSince1970 - foldAge, now: now.timeIntervalSince1970)
        if !folded.isEmpty {
            for key in Array(cache.files.keys) where cache.files[key]!.records.contains(where: { folded.contains($0.id) }) {
                // `filter` rather than `removeAll`, which would keep the folded records' capacity.
                cache.files[key]!.records = cache.files[key]!.records.filter { !folded.contains($0.id) }
            }
            records = records.filter { !folded.contains($0.id) }
            metadataChanged = true
        }
        var result = ActivitySnapshot.aggregate(records, folded: cache.folded, now: now, calendar: calendar,
                                                fallbackAccounts: fallbackAccounts)
        result.issues = issues; result.bytesRead = bytesRead; result.filesRead = filesRead
        if filesRead > 0 || metadataChanged {
            do {
                try fm.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try ActivityStore.encode(cache).write(to: cacheURL, options: .atomic)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cacheURL.path)
                needsSave = false
                // The JSON index is superseded once its history is safely in the new store.
                if let legacyURL, fm.fileExists(atPath: legacyURL.path) { try fm.removeItem(at: legacyURL) }
            } catch { result.issues += 1 }
        }
        return result
    }
}
