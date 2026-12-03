import Foundation

@main enum ActivityTests {
    static func require(_ condition: @autoclosure () -> Bool, _ message: String) { if !condition() { fatalError(message) } }
    static func line(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object) }
    static func main() throws {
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
        let cache = temp.appendingPathComponent("cache.json")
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
        // Simulate an old calendar-month cache whose files have not changed.
        var oldMessage = message
        oldMessage["timestamp"] = "2026-10-20T16:00:00Z"
        var oldBody = oldMessage["message"] as! [String:Any]; oldBody["id"] = "october"; oldMessage["message"] = oldBody
        try (line(oldMessage) + Data([10]) + line(message) + Data([10])).write(to:file)
        let backfillCache = temp.appendingPathComponent("backfill.json")
        let full = ActivityIndex(cacheURL:backfillCache,roots:[(.claude,logs)])
        require(full.scan(now:auditNow,calendar:calendar).total(nil,period:.month).tokens == 1300, "Read October records in the expanded window")
        var saved = try JSONSerialization.jsonObject(with:Data(contentsOf:backfillCache)) as! [String:Any]
        var files = saved["files"] as! [String:[String:Any]]
        let cachedPath = files.keys.first!
        var legacyFile = files[cachedPath]!
        legacyFile.removeValue(forKey:"indexedSince")
        legacyFile["records"] = (legacyFile["records"] as! [[String:Any]]).filter { ($0["timestamp"] as! Double) >= 1793505600 }
        files[cachedPath] = legacyFile
        // Deleted transcripts still have valid cached consumption and must survive migration.
        var deletedFile = legacyFile
        var deletedRecord = (legacyFile["records"] as! [[String:Any]])[0]; deletedRecord["id"] = "deleted-record"
        deletedFile["records"] = [deletedRecord]
        files[logs.appendingPathComponent("deleted.jsonl").path] = deletedFile
        saved["files"] = files
        try JSONSerialization.data(withJSONObject:saved).write(to:backfillCache)
        let migrated = ActivityIndex(cacheURL:backfillCache,roots:[(.claude,logs)])
        require(migrated.scan(now:auditNow,calendar:calendar).total(nil,period:.month).tokens == 1950, "Backfill unchanged legacy files while preserving deleted-transcript records")
        require(migrated.scan(now:auditNow,calendar:calendar).bytesRead == 0, "Migration backfill runs once")

        let archive = temp.appendingPathComponent("archived_sessions")
        try FileManager.default.createDirectory(at:archive,withIntermediateDirectories:true)
        let codexLines: [[String:Any]] = [
            ["type":"turn_context","payload":["model":"gpt-6.1-sol"]],
            ["type":"token_usage_record","timestamp":stamp,"payload":["response_id":"archived-response","usage":u]]
        ]
        try codexLines.reduce(into:Data()) { $0.append(line($1)); $0.append(10) }.write(to:archive.appendingPathComponent("archived.jsonl"))
        let archived = ActivityIndex(cacheURL:temp.appendingPathComponent("archive-index.json"),roots:[(.codex,archive)])
        require(archived.scan(now:auditNow,calendar:calendar).total(.codex,period:.month).tokens == 1100, "Archived Codex sessions remain part of the 30-day total")
        let fableLogs = temp.appendingPathComponent("fable-logs")
        try FileManager.default.createDirectory(at: fableLogs, withIntermediateDirectories: true)
        try (line(fableMessage) + Data([10])).write(to: fableLogs.appendingPathComponent("fable.jsonl"))
        let fableCache = temp.appendingPathComponent("fable-cache.json")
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
        let settingsCache = temp.appendingPathComponent("settings-cache.json")
        let settingsSnapshot = ActivityIndex(cacheURL: settingsCache, roots: [(.codex, settingsLogs)]).scan(now: now)
        require(settingsSnapshot.total(nil, period: .day).tokens == 2200
                && settingsSnapshot.total(nil, period: .day).unpricedTokens == 0
                && abs(settingsSnapshot.total(nil, period: .day).cost - 0.00459) < 1e-10,
                "Settings identify early usage, while later turn_context model changes remain respected")
        var settingsSaved = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsCache)) as! [String: Any]
        var settingsFiles = settingsSaved["files"] as! [String: [String: Any]]
        let settingsKey = settingsFiles.keys.first!
        var oldSettingsFile = settingsFiles[settingsKey]!
        var settingsRecords = oldSettingsFile["records"] as! [[String: Any]]
        settingsRecords[0]["model"] = "unknown"
        oldSettingsFile["records"] = settingsRecords
        oldSettingsFile.removeValue(forKey: "modelMetadataVersion")
        settingsFiles[settingsKey] = oldSettingsFile
        settingsSaved["files"] = settingsFiles
        try JSONSerialization.data(withJSONObject: settingsSaved).write(to: settingsCache)
        let repairedSettings = ActivityIndex(cacheURL: settingsCache, roots: [(.codex, settingsLogs)]).scan(now: now)
        require(repairedSettings.bytesRead > 0 && repairedSettings.total(nil, period: .day).unpricedTokens == 0
                && abs(repairedSettings.total(nil, period: .day).cost - 0.00459) < 1e-10,
                "Legacy unknown-model records are repaired from their original settings, never the session's latest model")
        require(ActivityIndex(cacheURL: settingsCache, roots: [(.codex, settingsLogs)]).scan(now: now).bytesRead == 0,
                "Model metadata repair runs once and preserves incremental indexing")
        print("Activity tests passed")
    }
}
