import Foundation

/// The JSON index format written before folding (version 1), kept here as an independent spec for migration tests.
struct LegacyIndex: Encodable {
    struct File: Encodable {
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
    var version = 1
    var files: [String: File]
}

@main enum ActivityTests {
    static func require(_ condition: @autoclosure () -> Bool, _ message: String) { if !condition() { fatalError(message) } }
    static func line(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object) }
    static func jsonl(_ objects: [[String: Any]]) -> Data { objects.reduce(into: Data()) { $0.append(line($1)); $0.append(10) } }

    /// Indexes a transcript the way version 1 did, so an unchanged file resumes after migration.
    static func legacyFile(_ url: URL, provider: Provider, earliest: Double) throws -> LegacyIndex.File {
        let data = try Data(contentsOf: url)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        var file = LegacyIndex.File()
        var position = 0
        for line in data.split(separator: 10, omittingEmptySubsequences: false).dropLast() {
            file.records += ActivityParser.parse(Data(line), provider: provider, state: &file.state,
                fallbackID: "\(provider.rawValue):\(url.path):\(position)").filter { $0.timestamp >= earliest }
            position += line.count + 1
        }
        file.inode = (attributes[.systemFileNumber] as! NSNumber).uint64Value
        file.offset = UInt64(position); file.size = UInt64(data.count)
        file.modified = (attributes[.modificationDate] as! Date).timeIntervalSince1970
        file.indexedSince = earliest
        file.guardBytes = data[max(0, position - 64)..<position]
        if provider == .codex { file.ownerChecked = true; file.modelMetadataVersion = 1 }
        return file
    }

    static func transcriptPaths(_ root: URL) -> [URL] {
        (FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "jsonl" }
    }

    /// Every figure the panel can show: each period and history offset, provider, account and chart bucket.
    static func panelFigures(_ snapshot: ActivitySnapshot) -> [String: (tokens: Int64, cost: Double, unpriced: Int64, unknown: Set<String>)] {
        var figures: [String: (Int64, Double, Int64, Set<String>)] = [:]
        func put(_ key: String, _ total: ActivityTotal) { figures[key] = (total.tokens, total.cost, total.unpricedTokens, total.unknownModels) }
        for period in ActivityPeriod.allCases {
            var offset = 0
            while true {
                let window = snapshot.window(period, offset: offset)
                let prefix = "\(period.rawValue)\(offset)"
                put(prefix, window.total(nil)); put(prefix + " unassigned", window.unassigned)
                for provider in Provider.allCases { put(prefix + " " + provider.rawValue, window.total(provider)) }
                for account in Set(window.buckets.flatMap { $0.accounts.keys }) { put(prefix + " " + account, window.total(accountID: account)) }
                for bucket in window.buckets { put(prefix + " @\(bucket.start.timeIntervalSince1970)", bucket.total(nil)) }
                guard window.hasEarlierPeriod else { break }
                offset += 1
            }
        }
        return figures
    }

    static func requireSameFigures(_ a: ActivitySnapshot, _ b: ActivitySnapshot, _ message: String) {
        let left = panelFigures(a), right = panelFigures(b)
        require(Set(left.keys) == Set(right.keys), message + " (same windows, providers and accounts)")
        for (key, l) in left {
            let r = right[key]!
            require(l.tokens == r.tokens && l.unpriced == r.unpriced && l.unknown == r.unknown && abs(l.cost - r.cost) < 1e-9,
                    message + " (\(key))")
        }
    }
    static func main() throws {
        // Never read the user's downloaded price list.
        let pricesDir = FileManager.default.temporaryDirectory.appendingPathComponent("usage-bar-prices-\(UUID().uuidString)")
        ActivityPricing.communityPrices = CommunityPrices(cacheURL: pricesDir.appendingPathComponent("none.json"))
        try communityPriceTests(pricesDir)
        ActivityPricing.communityPrices = CommunityPrices(cacheURL: pricesDir.appendingPathComponent("none.json"))

        let stamp = "2026-11-04T16:00:00Z"
        var claude = ActivityParserState()
        let message: [String: Any] = ["type":"assistant", "timestamp":stamp, "requestId":"req1",
            "message":["id":"msg1", "model":"claude-opus-5-5", "usage":[
                "input_tokens":100, "cache_read_input_tokens":200, "cache_creation_input_tokens":300,
                "cache_creation":["ephemeral_1h_input_tokens":100], "output_tokens":50,
                "output_tokens_details":["thinking_tokens":20]]]]
        let records = ActivityParser.parse(line(message), provider:.claude, state:&claude, fallbackID:"fallback")
        require(records.count == 1 && records[0].tokens == 650, "Reasoning is included in output and must not be counted twice")
        require(records[0].write == 200 && records[0].writeLong == 100, "Separate 5m and 1h Claude cache writes")
        require(abs(ActivityPricing.cost(records[0])! - 0.00324) < 1e-10, "Price uncached, cached, both write durations and output independently")
        let now = ISO8601DateFormatter().date(from:"2026-11-04T18:00:00Z")!
        let duplicate = ActivitySnapshot.aggregate(records + records, now:now)
        require(duplicate.total(.claude, period:.day).tokens == 650, "Repeated Claude blocks are a single response")

        // Official Fable 5.2 rates: input, output, cache read, 5m write, 1h write (USD/MTok).
        for (field, expected) in [("input", 8.0), ("output", 40.0), ("cached", 0.2), ("write", 10.0), ("writeLong", 16.0)] {
            var priced = ActivityRecord(id: "fable-rate-" + field, timestamp: now.timeIntervalSince1970,
                provider: .claude, model: "claude-fable-5-2", input: 0, cached: 0, write: 0, writeLong: 0, output: 0)
            switch field {
            case "input": priced.input = 1_000_000
            case "output": priced.output = 1_000_000
            case "cached": priced.cached = 1_000_000
            case "write": priced.write = 1_000_000
            default: priced.writeLong = 1_000_000
            }
            require(ActivityPricing.cost(priced).map { abs($0 - expected) < 1e-10 } == true,
                    "Fable 5.2 must price each token category at the published rate, including long contexts")
            priced.speed = "fast"
            require(abs(ActivityPricing.cost(priced)! - expected * 2) < 1e-10, "Fable Fast doubles every token category")
            priced.geo = "us"
            require(abs(ActivityPricing.cost(priced)! - expected * 2.2) < 1e-10, "Fable Fast and US residency premiums stack")
        }
        var fableMessage = message
        var fableBody = fableMessage["message"] as! [String: Any]
        fableBody["model"] = "claude-fable-5-2"
        fableMessage["message"] = fableBody
        var fableState = ActivityParserState()
        let fableRecords = ActivityParser.parse(line(fableMessage), provider: .claude, state: &fableState, fallbackID: "fable")
        require(fableRecords.count == 1 && fableRecords[0].tokens == 650,
                "Real Claude usage shape includes Fable tokens without double-counting thinking")
        for alias in ["claude-fable-5-2", "claude-fable-5-2-20261109", "claude-fable-5-2[1m]", "CLAUDE-FABLE-5-2", "claude-mythos-5-2"] {
            var aliased = fableRecords[0]; aliased.model = alias
            require(ActivityPricing.cost(aliased).map { abs($0 - 0.00644) < 1e-10 } == true,
                    "Supported Fable/Mythos 5.2 identifiers retain the same published price")
        }
        var fastAlias = fableRecords[0]; fastAlias.model = "claude-fable-5-2-fast"
        require(abs(ActivityPricing.cost(fastAlias)! - 0.01288) < 1e-10, "Foundry's explicit Fast model ID carries its premium")
        fastAlias.speed = "fast"
        require(abs(ActivityPricing.cost(fastAlias)! - 0.01288) < 1e-10, "Fast model ID and metadata must not apply the premium twice")
        let fableSnapshot = ActivitySnapshot.aggregate(fableRecords + fableRecords, now: now)
        for period in ActivityPeriod.allCases {
            let total = fableSnapshot.total(.claude, period: period)
            require(total.tokens == 650 && abs(total.cost - 0.00644) < 1e-10
                    && total.unpricedTokens == 0 && total.unknownModels.isEmpty && !total.costText.hasPrefix("≥"),
                    "Fable contributes both tokens and a complete deduplicated cost to daily, weekly and monthly stats")
        }
        var originalFable = fableRecords[0]; originalFable.model = "claude-fable-5"
        require(ActivityPricing.cost(originalFable).map { abs($0 - 0.0082) < 1e-10 } == true,
                "Fable 5 has its own published rate, including $1/MTok cache reads rather than Fable 5.1's $0.25")
        originalFable.model = "claude-fable-5-20260609"
        require(abs(ActivityPricing.cost(originalFable)! - 0.0082) < 1e-10, "Dated Fable 5 identifiers are priced")
        originalFable.model = "claude-fable-5-1"
        require(abs(ActivityPricing.cost(originalFable)! - 0.00805) < 1e-10, "Fable 5.1 pricing remains unchanged")
        var reviewer = fableRecords[0]; reviewer.provider = .codex; reviewer.model = "codex-auto-review"
        require(ActivityPricing.cost(reviewer) == nil, "An internal reviewer with no verified public API rate must not inherit another model's price")

        var codex = ActivityParserState()
        _ = ActivityParser.parse(line(["type":"turn_context", "payload":["model":"gpt-6.1-sol"]]), provider:.codex, state:&codex, fallbackID:"ctx")
        let u: [String:Any] = ["input_tokens":1000, "cached_input_tokens":800, "cache_write_input_tokens":100, "output_tokens":100, "reasoning_output_tokens":50, "total_tokens":1100]
        let canonical = ActivityParser.parse(line(["type":"token_usage_record", "timestamp":stamp, "payload":["response_id":"resp1", "usage":u]]), provider:.codex, state:&codex, fallbackID:"record")
        require(canonical[0].input == 100 && canonical[0].tokens == 1100, "Codex cached input and writes are subsets of input")
        let count: [String:Any] = ["type":"event_msg", "timestamp":stamp, "payload":["type":"token_count", "info":["last_token_usage":u,"total_token_usage":u]]]
        require(ActivityParser.parse(line(count), provider:.codex, state:&codex, fallbackID:"snapshot").isEmpty, "Do not count both canonical usage and token_count")
        require(ActivityParser.parse(line(count), provider:.codex, state:&codex, fallbackID:"replay").isEmpty, "Do not count repeated cumulative snapshots")
        var legacy = ActivityParserState(); legacy.model = "gpt-6.1-sol"
        require(ActivityParser.parse(line(count), provider:.codex, state:&legacy, fallbackID:"old").count == 1, "Support legacy token_count logs")
        require(ActivityParser.parse(line(count), provider:.codex, state:&legacy, fallbackID:"old-replay").isEmpty, "Deduplicate legacy snapshots")
        var large = canonical[0]
        large.input = 300_000; large.cached = 0; large.write = 0; large.output = 100_000
        require(abs(ActivityPricing.cost(large)! - 2.7) < 1e-10, "Long-context API equivalent applies input and output premiums per request")
        large.speed = "fast"
        require(abs(ActivityPricing.cost(large)! - 5.4) < 1e-10, "Known Fast tier includes its premium")

        let promotionEnd = ISO8601DateFormatter().date(from: "2027-03-01T08:00:00Z")!
        for (model, shortCost, longCost) in [("gpt-6.2-sol", 0.0196, 1.2302), ("gpt-6.2-astra", 0.0784, 4.9208)] {
            var request = ActivityRecord(id: model, timestamp: now.timeIntervalSince1970,
                provider: .codex, model: model, input: 1_000, cached: 1_000, write: 1_000, writeLong: 1_000, output: 1_000)
            require(ActivityPricing.cost(request).map { abs($0 - shortCost) < 1e-10 } == true,
                    "Price GPT-6.2 input, output and cache at the published standard rates")
            request.input = 300_000
            request.speed = "priority"
            let priced = ActivitySnapshot.aggregate([request], now: now).total(.codex, period: .day)
            require(priced.tokens == request.tokens && priced.unpricedTokens == 0 && abs(priced.cost - longCost * 2) < 1e-10,
                    "Include GPT-6.2 in Codex totals with long-context and Fast rates")
            request.speed = "ultrafast"
            require(abs(ActivityPricing.cost(request, asOf: promotionEnd.addingTimeInterval(-1))! - longCost * 3) < 1e-10,
                    "Ultrafast uses the introductory rate through February 28 Pacific time")
            require(abs(ActivityPricing.cost(request, asOf: promotionEnd)! - longCost * 6) < 1e-10,
                    "Ultrafast switches to the list rate at midnight Pacific time")
        }

        var unknown = canonical[0]; unknown.id = "unknown"; unknown.model = "private-model"
        let partial = ActivitySnapshot.aggregate(canonical + [unknown] + records, now:now)
        require(partial.total(nil, period:.day).tokens == 2850, "Combined total must add both providers")
        require(partial.total(.codex, period:.day).unpricedTokens == 1100, "Unknown model tokens count without inventing a price")
        require(partial.total(nil, period:.day).costText.hasPrefix("≥"), "Incomplete pricing is a lower bound")

        for period in ActivityPeriod.allCases {
            require(partial.total(nil, period:period).tokens == partial.total(.claude, period:period).tokens + partial.total(.codex, period:period).tokens,
                "Every segmented-control period must reconcile provider and combined totals")
        }
        var calendar = Calendar(identifier:.gregorian); calendar.timeZone = TimeZone(identifier:"America/New_York")!
        let date = ISO8601DateFormatter().date(from:"2026-11-01T04:30:00Z")!
        require(ActivityPeriod.day.start(now:date, calendar:calendar).timeIntervalSince1970 == 1793505600, "D uses local midnight, including DST")
        let auditNow = ISO8601DateFormatter().date(from:"2026-11-04T18:00:00Z")!
        let week = ActivityPeriod.week.start(now:auditNow, calendar:calendar)
        let month = ActivityPeriod.month.start(now:auditNow, calendar:calendar)
        require(week == ISO8601DateFormatter().date(from:"2026-10-29T04:00:00Z")!, "Last 7 days includes today and crosses fall DST at local midnight")
        require(month == ISO8601DateFormatter().date(from:"2026-10-06T04:00:00Z")!, "Last 30 days crosses the month boundary")
        let spring = ISO8601DateFormatter().date(from:"2026-03-10T16:00:00Z")!
        require(ActivityPeriod.week.start(now:spring,calendar:calendar) == ISO8601DateFormatter().date(from:"2026-03-04T05:00:00Z")!, "Last 7 days crosses spring DST at local midnight")
        func record(at timestamp: Double, id: String) -> ActivityRecord {
            var r = records[0]; r.id = id; r.timestamp = timestamp; return r
        }
        let boundaries = ActivitySnapshot.aggregate([
            record(at:week.timeIntervalSince1970-0.001,id:"before-week"),
            record(at:week.timeIntervalSince1970,id:"week-start"),
            record(at:month.timeIntervalSince1970-0.001,id:"before-month"),
            record(at:month.timeIntervalSince1970,id:"month-start"),
            record(at:auditNow.timeIntervalSince1970+1,id:"future")
        ],now:auditNow,calendar:calendar)
        require(boundaries.total(nil,period:.week).tokens == 650, "Include the exact 7-day boundary, exclude older and future records")
        require(boundaries.total(nil,period:.month).tokens == 1950, "Include the exact 30-day boundary")

        let fallBack = ActivitySnapshot.aggregate([
            record(at:1793511000,id:"first-0130"),
            record(at:1793514600,id:"second-0130")
        ],now:auditNow,calendar:calendar).window(.day, offset:3)
        require(fallBack.buckets.count == 25, "A fall-back day preserves both repeated hours")
        require(fallBack.buckets[1].total(nil).tokens == 650 && fallBack.buckets[2].total(nil).tokens == 650,
                "Repeated wall-clock hours keep separate usage")
        let previousMonth = boundaries.window(.month, offset:1)
        require(previousMonth.buckets.count == 30 && previousMonth.total(nil).tokens == 650,
                "The previous month includes the record just outside the current 30-day window")
        require(abs(previousMonth.total(nil).cost - 0.00324) < 1e-10,
                "History buckets preserve the API estimate")
        require(!boundaries.window(.month, offset:2).hasEarlierPeriod, "Stop at the 90-day history boundary")

        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("usage-bar-activity-tests-\(UUID())")
        defer { try? FileManager.default.removeItem(at:temp) }
        let logs = temp.appendingPathComponent("logs")
        try FileManager.default.createDirectory(at:logs, withIntermediateDirectories:true)
        let file = logs.appendingPathComponent("test.jsonl")
        var bytes = line(message); bytes.append(10); bytes.append(line(message)); bytes.append(10)
        try bytes.write(to:file)
        let cache = temp.appendingPathComponent("cache.bin")
        let index = ActivityIndex(cacheURL:cache, roots:[(.claude,logs)])
        let first = index.scan(now:now)
        require(first.total(nil,period:.day).tokens == 650, "File scans deduplicate responses")
        require(index.scan(now:now).bytesRead == 0, "Unchanged logs must not be read again")
        var next = message; var m = next["message"] as! [String:Any]; m["id"] = "msg2"; next["message"] = m
        let encoded = line(next)
        let handle = try FileHandle(forWritingTo:file); try handle.seekToEnd(); try handle.write(contentsOf:encoded.prefix(encoded.count / 2)); try handle.close()
        require(index.scan(now:now).total(nil,period:.day).tokens == 650, "Ignore incomplete append without losing the prior records")
        let append = try FileHandle(forWritingTo:file); try append.seekToEnd(); try append.write(contentsOf:encoded.suffix(encoded.count - encoded.count / 2) + Data([10])); try append.close()
        require(index.scan(now:now).total(nil,period:.day).tokens == 1300, "Read a completed append exactly once")
        let restarted = ActivityIndex(cacheURL:cache, roots:[(.claude,logs)])
        let warm = restarted.scan(now:now)
        require(warm.bytesRead == 0 && warm.total(nil,period:.day).tokens == 1300, "Restart must reuse the persisted token-only index")
        try (line(next) + Data([10])).write(to:file)
        require(index.scan(now:now).total(nil,period:.day).tokens == 650, "A truncated log is reindexed rather than retaining obsolete records")
        // A version 1 JSON index from before the 90-day window: files lack indexedSince and hold only November.
        var oldMessage = message
        oldMessage["timestamp"] = "2026-10-20T16:00:00Z"
        var oldBody = oldMessage["message"] as! [String:Any]; oldBody["id"] = "october"; oldMessage["message"] = oldBody
        try (line(oldMessage) + Data([10]) + line(message) + Data([10])).write(to:file)
        let auditEarliest = ActivitySnapshot.historyStart(now: auditNow, calendar: calendar).timeIntervalSince1970
        var legacyLog = try legacyFile(transcriptPaths(logs)[0], provider: .claude, earliest: auditEarliest)
        legacyLog.indexedSince = nil
        legacyLog.records = legacyLog.records.filter { $0.timestamp >= 1793505600 }
        // Deleted transcripts still have valid cached consumption and must survive migration.
        var deletedRecord = legacyLog.records[0]; deletedRecord.id = "deleted-record"
        let deletedPath = logs.appendingPathComponent("deleted.jsonl").path
        let legacyURL = temp.appendingPathComponent("activity-index.json")
        try JSONEncoder().encode(LegacyIndex(files: [transcriptPaths(logs)[0].path: legacyLog,
            deletedPath: LegacyIndex.File(modified: auditNow.timeIntervalSince1970, indexedSince: auditEarliest, records: [deletedRecord])]))
            .write(to: legacyURL)
        let backfillCache = temp.appendingPathComponent("backfill.bin")
        let migrated = ActivityIndex(cacheURL:backfillCache,legacyURL:legacyURL,roots:[(.claude,logs)])
        require(migrated.scan(now:auditNow,calendar:calendar).total(nil,period:.month).tokens == 1950, "Backfill unchanged legacy files while preserving deleted-transcript records")
        require(!FileManager.default.fileExists(atPath: legacyURL.path) && FileManager.default.fileExists(atPath: backfillCache.path),
                "The JSON index is replaced by the compact index once migrated")
        require(migrated.foldedResponses == 1, "History older than the fold age is kept as folded totals")
        require(migrated.scan(now:auditNow,calendar:calendar).bytesRead == 0, "Migration backfill runs once")
        let reopened = ActivityIndex(cacheURL:backfillCache,roots:[(.claude,logs)]).scan(now:auditNow,calendar:calendar)
        require(reopened.bytesRead == 0 && reopened.total(nil,period:.month).tokens == 1950,
                "The compact index keeps folded and recent history across restarts")
        require(ActivityIndex(cacheURL: temp.appendingPathComponent("other.bin"), roots: [(.claude, logs)]).foldedResponses == 0,
                "A custom index location never migrates the user's own JSON index")

        let archive = temp.appendingPathComponent("archived_sessions")
        try FileManager.default.createDirectory(at:archive,withIntermediateDirectories:true)
        let codexLines: [[String:Any]] = [
            ["type":"turn_context","payload":["model":"gpt-6.1-sol"]],
            ["type":"token_usage_record","timestamp":stamp,"payload":["response_id":"archived-response","usage":u]]
        ]
        try codexLines.reduce(into:Data()) { $0.append(line($1)); $0.append(10) }.write(to:archive.appendingPathComponent("archived.jsonl"))
        let archived = ActivityIndex(cacheURL:temp.appendingPathComponent("archive-index.bin"),roots:[(.codex,archive)])
        require(archived.scan(now:auditNow,calendar:calendar).total(.codex,period:.month).tokens == 1100, "Archived Codex sessions remain part of the 30-day total")
        let fableLogs = temp.appendingPathComponent("fable-logs")
        try FileManager.default.createDirectory(at: fableLogs, withIntermediateDirectories: true)
        try (line(fableMessage) + Data([10])).write(to: fableLogs.appendingPathComponent("fable.jsonl"))
        let fableCache = temp.appendingPathComponent("fable-cache.bin")
        _ = ActivityIndex(cacheURL: fableCache, roots: [(.claude, fableLogs)]).scan(now: now)
        let warmFable = ActivityIndex(cacheURL: fableCache, roots: [(.claude, fableLogs)]).scan(now: now)
        require(warmFable.bytesRead == 0 && warmFable.total(.claude, period: .day).unpricedTokens == 0
                && abs(warmFable.total(.claude, period: .day).cost - 0.00644) < 1e-10,
                "Previously indexed Fable usage is repriced from token metadata without replaying transcripts")
        // Some Codex logs emit usage after settings but before the first turn_context.
        let settingsLogs = temp.appendingPathComponent("settings-logs")
        try FileManager.default.createDirectory(at: settingsLogs, withIntermediateDirectories: true)
        let settingsEvents: [[String: Any]] = [
            ["type": "event_msg", "payload": ["type": "thread_settings_applied", "thread_settings": [
                "model": "gpt-6.1-terra", "service_tier": "priority"]]],
            ["type": "token_usage_record", "timestamp": stamp, "payload": ["response_id": "before-context", "usage": u]],
            ["type": "turn_context", "payload": ["model": "gpt-6.1-sol"]],
            ["type": "token_usage_record", "timestamp": stamp, "payload": ["response_id": "after-switch", "usage": u]]
        ]
        try settingsEvents.reduce(into: Data()) { $0.append(line($1)); $0.append(10) }
            .write(to: settingsLogs.appendingPathComponent("settings.jsonl"))
        let settingsCache = temp.appendingPathComponent("settings-cache.bin")
        let settingsSnapshot = ActivityIndex(cacheURL: settingsCache, roots: [(.codex, settingsLogs)]).scan(now: now)
        require(settingsSnapshot.total(nil, period: .day).tokens == 2200
                && settingsSnapshot.total(nil, period: .day).unpricedTokens == 0
                && abs(settingsSnapshot.total(nil, period: .day).cost - 0.00459) < 1e-10,
                "Settings identify early usage, while later turn_context model changes remain respected")
        // A version 1 index written before model metadata repair.
        let settingsPath = transcriptPaths(settingsLogs)[0]
        var oldSettingsFile = try legacyFile(settingsPath, provider: .codex,
            earliest: ActivitySnapshot.historyStart(now: now, calendar: .current).timeIntervalSince1970)
        oldSettingsFile.records[0].model = "unknown"
        oldSettingsFile.modelMetadataVersion = nil
        let settingsLegacy = temp.appendingPathComponent("settings-legacy.json")
        try JSONEncoder().encode(LegacyIndex(files: [settingsPath.path: oldSettingsFile])).write(to: settingsLegacy)
        let repairedCache = temp.appendingPathComponent("settings-repaired.bin")
        let repairedSettings = ActivityIndex(cacheURL: repairedCache, legacyURL: settingsLegacy, roots: [(.codex, settingsLogs)]).scan(now: now)
        require(repairedSettings.bytesRead > 0 && repairedSettings.total(nil, period: .day).unpricedTokens == 0
                && abs(repairedSettings.total(nil, period: .day).cost - 0.00459) < 1e-10,
                "Legacy unknown-model records are repaired from their original settings, never the session's latest model")
        require(ActivityIndex(cacheURL: repairedCache, roots: [(.codex, settingsLogs)]).scan(now: now).bytesRead == 0,
                "Model metadata repair runs once and preserves incremental indexing")

        // Migration and folding keep every figure of a version 1 index: copies, owners, deleted transcripts,
        // context-tier pricing, unknown models and history navigation.
        let homes = temp.appendingPathComponent("homes")
        let claudeHome = homes.appendingPathComponent("claude-personal")
        let workCodex = homes.appendingPathComponent("codex-work"), homeCodex = homes.appendingPathComponent("codex-home")
        for folder in [claudeHome.appendingPathComponent("projects/repo/subagents"), workCodex.appendingPathComponent("sessions"),
                       homeCodex.appendingPathComponent("sessions")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try line(["tokens": ["account_id": "acct-work"]]).write(to: workCodex.appendingPathComponent("auth.json"))
        try line(["tokens": ["account_id": "acct-home"]]).write(to: homeCodex.appendingPathComponent("auth.json"))
        let workspaces = [
            UsageWorkspace(id: "personal", name: "Personal", profiles: [
                AccountProfile(id: "workspace:personal:claude", provider: .claude, name: "Personal", homePath: claudeHome.path, usesCurrentHome: false),
                AccountProfile(id: "workspace:personal:codex", provider: .codex, name: "Personal", homePath: homeCodex.path, usesCurrentHome: false)], isActivityFallback: true),
            UsageWorkspace(id: "work", name: "Work", profiles: [
                AccountProfile(id: "workspace:obvious:codex", provider: .codex, name: "Work", homePath: workCodex.path, usesCurrentHome: false)])
        ]
        func at(_ hoursAgo: Double) -> String {
            let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f.string(from: auditNow.addingTimeInterval(-hoursAgo * 3600))
        }
        func claudeLine(_ id: String, _ hoursAgo: Double, model: String = "claude-opus-5-5", input: Int = 1_000,
                        speed: String? = nil, geo: String? = nil) -> [String: Any] {
            var usage: [String: Any] = ["input_tokens": input, "cache_read_input_tokens": 2_000,
                "cache_creation_input_tokens": 300, "cache_creation": ["ephemeral_1h_input_tokens": 100], "output_tokens": 400]
            if let speed { usage["speed"] = speed }
            if let geo { usage["inference_geo"] = geo }
            return ["type": "assistant", "timestamp": at(hoursAgo), "requestId": "req-" + id,
                    "message": ["id": id, "model": model, "usage": usage]]
        }
        func codexLog(owner: String, _ responses: [(String, Double, Int)]) -> [[String: Any]] {
            [["type": "session_meta", "timestamp": at(2_000), "payload": ["creator_account_id": owner]],
             ["type": "turn_context", "payload": ["model": "gpt-6.2-sol"]]]
            + responses.map { id, hoursAgo, input in
                ["type": "token_usage_record", "timestamp": at(hoursAgo), "payload": ["response_id": id,
                    "usage": ["input_tokens": input, "cached_input_tokens": input / 2, "output_tokens": 700]]] }
        }
        // Minutes past the hour are deliberate: folded 15-minute slots must land in half-hour time zones' hours.
        let projects = claudeHome.appendingPathComponent("projects/repo")
        try jsonl([claudeLine("m-old40", 960.7), claudeLine("m-old10", 240.4, model: "claude-haiku-5-5", input: 150_000),
                   claudeLine("m-fable", 72.6, model: "claude-fable-5-2", speed: "fast", geo: "us"),
                   claudeLine("m-unknown", 480.25, model: "private-model"), claudeLine("m-recent", 1.2),
                   // Two short requests in one slot: their folded sum must keep the short-context rate.
                   claudeLine("m-haiku-a", 300.1, model: "claude-haiku-5-5", input: 60_000),
                   claudeLine("m-haiku-b", 300.15, model: "claude-haiku-5-5", input: 60_000)])
            .write(to: projects.appendingPathComponent("a.jsonl"))
        try jsonl([claudeLine("m-old40", 960.7), claudeLine("m-recent", 1.2)]).write(to: projects.appendingPathComponent("b.jsonl"))
        try jsonl([claudeLine("m-old60", 1_440.9, model: "claude-sonnet-5-5")])
            .write(to: projects.appendingPathComponent("subagents/agent.jsonl"))
        try jsonl(codexLog(owner: "acct-work", [("resp-long", 480.75, 300_000), ("resp-recent", 2.3, 9_000)]))
            .write(to: workCodex.appendingPathComponent("sessions/x.jsonl"))
        // The same response under two known accounts has no unique owner and uses the Personal fallback.
        try jsonl(codexLog(owner: "acct-home", [("resp-long", 480.75, 300_000), ("resp-home", 144.1, 5_000),
                                                  ("resp-short-a", 200.1, 150_000), ("resp-short-b", 200.15, 150_000)]))
            .write(to: homeCodex.appendingPathComponent("sessions/y.jsonl"))
        var legacyFiles: [String: LegacyIndex.File] = [:]
        for (provider, root) in [(Provider.claude, claudeHome.appendingPathComponent("projects")),
                                 (.codex, workCodex.appendingPathComponent("sessions")), (.codex, homeCodex.appendingPathComponent("sessions"))] {
            for path in transcriptPaths(root) { legacyFiles[path.path] = try legacyFile(path, provider: provider, earliest: auditEarliest) }
        }
        var gone = try legacyFile(projects.appendingPathComponent("a.jsonl"), provider: .claude, earliest: auditEarliest)
        gone.records = [gone.records[1]]
        var goneOnly = gone.records[0]; goneOnly.id = "claude:gone:req-gone"; goneOnly.timestamp -= 5 * 86_400
        gone.records.append(goneOnly)
        legacyFiles[projects.appendingPathComponent("gone.jsonl").path] = gone
        let legacyData = try JSONEncoder().encode(LegacyIndex(files: legacyFiles))
        try legacyData.write(to: homes.appendingPathComponent("unfolded.json"))
        try legacyData.write(to: homes.appendingPathComponent("folded.json"))
        let unfolded = ActivityIndex(cacheURL: homes.appendingPathComponent("unfolded.bin"),
            legacyURL: homes.appendingPathComponent("unfolded.json"),
            workspaces: workspaces, foldAge: .infinity)
        let foldedURL = homes.appendingPathComponent("folded.bin")
        let foldedIndex = ActivityIndex(cacheURL: foldedURL, legacyURL: homes.appendingPathComponent("folded.json"), workspaces: workspaces)
        let expected = unfolded.scan(now: auditNow, calendar: calendar)
        let actual = foldedIndex.scan(now: auditNow, calendar: calendar)
        require(expected.bytesRead == 0 && actual.bytesRead == 0, "Unchanged transcripts resume after migration without being re-read")
        require(unfolded.foldedResponses == 0 && foldedIndex.foldedResponses == 12, "Distinct responses older than 48 hours are folded once")
        requireSameFigures(expected, actual, "Migration and folding keep every panel figure")
        let folded30 = actual.window(.month)
        require(folded30.total(accountID: "workspace:obvious:codex").tokens == 9_700
                && folded30.total(accountID: "workspace:personal:codex").tokens == 300_700 + 5_700 + 2 * 150_700
                && folded30.unassigned.tokens == 0 && folded30.total(nil).unpricedTokens == 3_700,
                "Known owners, conflicting owners and unknown models keep their attribution once folded")
        for zone in ["America/New_York", "Asia/Kolkata", "Asia/Kathmandu"] {
            var zoned = Calendar(identifier: .gregorian); zoned.timeZone = TimeZone(identifier: zone)!
            requireSameFigures(unfolded.scan(now: auditNow, calendar: zoned),
                               ActivityIndex(cacheURL: foldedURL, workspaces: workspaces).scan(now: auditNow, calendar: zoned),
                               "A restarted compact index keeps every figure in \(zone)")
        }
        // A resumed session copies earlier responses into a new transcript; they were already counted.
        try jsonl([claudeLine("m-old40", 960.7), claudeLine("m-old10", 240.4, model: "claude-haiku-5-5", input: 150_000),
                   claudeLine("m-new", 0.5)]).write(to: projects.appendingPathComponent("resumed.jsonl"))
        let resumed = ActivityIndex(cacheURL: foldedURL, workspaces: workspaces).scan(now: auditNow, calendar: calendar)
        require(resumed.bytesRead > 0 && resumed.total(nil, period: .month).tokens == actual.total(nil, period: .month).tokens + 3_700,
                "Copies of folded responses are not counted again")
        print("Activity tests passed")
    }

    static func communityPriceTests(_ dir: URL) throws {
        let list: [String: Any] = [
            "sample_spec": ["mode": "chat"],
            "gpt-9-nova": ["mode": "responses", "litellm_provider": "openai",
                "input_cost_per_token": 2e-06, "output_cost_per_token": 1e-05, "cache_read_input_token_cost": 2e-07,
                "cache_creation_input_token_cost": 2.5e-06, "cache_creation_input_token_cost_above_12hr": 5e-06,
                "input_cost_per_token_above_272k_tokens": 4e-06, "output_cost_per_token_above_272k_tokens": 1.5e-05,
                "input_cost_per_token_priority": 4e-06],
            "claude-opus-9": ["mode": "chat", "input_cost_per_token": 1e-06, "output_cost_per_token": 5e-06,
                "cache_creation_input_token_cost_above_1hr": 2e-06],
            "claude-opus-5-5": ["mode": "chat", "input_cost_per_token": 1e-03, "output_cost_per_token": 1e-03],
            "azure/gpt-9-nova": ["mode": "chat", "input_cost_per_token": 1.0, "output_cost_per_token": 1.0],
            "text-embedding-9": ["mode": "embedding", "input_cost_per_token": 1e-07],
        ]
        let parsed = CommunityPrices.parse(try JSONSerialization.data(withJSONObject: list))!
        require(Set(parsed.keys) == ["gpt-9-nova", "claude-opus-9", "claude-opus-5-5"],
                "Keep first-party chat models only: no provider-prefixed, embedding or spec entries")
        require(parsed["gpt-9-nova"]!.above?["272k"]?.input == 4e-06 && parsed["gpt-9-nova"]!.above?["272k"]?.cacheRead == 2e-07,
                "Read long-context tiers, falling back to base rates for fields a tier doesn't list")
        require(parsed["gpt-9-nova"]!.cacheWriteLong == 5e-06 && parsed["claude-opus-9"]!.cacheWriteLong == 2e-06,
                "Long cache writes come from the 12-hour (OpenAI) or 1-hour (Anthropic) field")
        require(abs(parsed["claude-opus-9"]!.cacheRead - 1e-07) < 1e-15 && abs(parsed["claude-opus-9"]!.cacheWrite - 1.25e-06) < 1e-15,
                "Missing cache rates fall back to the usual 0.1× read and 1.25× write")
        require(CommunityPrices.tokens("272k") == 272_000 && CommunityPrices.tokens("1m") == 1_000_000 && CommunityPrices.tokens("12hr") == nil,
                "Parse tier labels")

        // A saved copy loads on launch, and its rates price models the bundled table doesn't list.
        let cacheURL = dir.appendingPathComponent("model-prices.json")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        struct Saved: Encodable { var etag: String?; var checkedAt: Date; var models: [String: CommunityPrices.Rates] }
        try encoder.encode(Saved(etag: "x", checkedAt: Date(), models: parsed)).write(to: cacheURL)
        let prices = CommunityPrices(cacheURL: cacheURL)
        require(prices.modelCount == 3, "Load the saved price list")
        ActivityPricing.communityPrices = prices

        let now = Date()
        var request = ActivityRecord(id: "nova", timestamp: now.timeIntervalSince1970, provider: .codex, model: "gpt-9-nova",
            input: 100_000, cached: 0, write: 0, writeLong: 0, output: 1_000_000)
        require(abs(ActivityPricing.cost(request)! - 10.2) < 1e-9, "Price an unbundled model from the community list")
        request.speed = "priority"
        require(abs(ActivityPricing.cost(request)! - 20.4) < 1e-9, "Fast mode doubles community rates too")
        request.speed = "standard"
        request.input = 300_000; request.output = 0
        require(abs(ActivityPricing.cost(request)! - 1.2) < 1e-9, "Use the community long-context tier, without the bundled premium on top")
        require(abs(ActivityPricing.cost(request, tier: 2)! - 1.2) < 1e-9, "Folded history keeps its long-context tier")
        request.model = "gpt-9-nova-fast"; request.input = 100_000; request.output = 1_000_000
        require(abs(ActivityPricing.cost(request)! - 20.4) < 1e-9, "A -fast model id uses its base rates at the fast premium")

        var bundled = request
        bundled.provider = .claude; bundled.model = "claude-opus-5-5"; bundled.input = 1_000_000; bundled.output = 0
        require(abs(ActivityPricing.cost(bundled)! - 4) < 1e-9, "Bundled rates win over the community list")
        bundled.model = "claude-unknown-1"
        require(ActivityPricing.cost(bundled) == nil, "Models in neither list stay unpriced")
    }
}
