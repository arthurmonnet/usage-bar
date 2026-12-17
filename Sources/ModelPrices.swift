import Foundation

/// Rates from LiteLLM's community price list, for models the bundled table doesn't know yet.
/// Checked at most hourly with a conditional request; the last good copy is kept on disk.
final class CommunityPrices {
    static let shared = CommunityPrices()
    static let sourceURL = URL(string: "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json")!
    static let defaultCacheURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".usage-bar/model-prices.json")
    static let checkInterval: TimeInterval = 3600

    /// Per-token rates for one model; `above` holds the same five rates past a per-request context size.
    struct Rates: Codable, Equatable {
        var input: Double, output: Double, cacheRead: Double, cacheWrite: Double, cacheWriteLong: Double
        var above: [String: Rates]? = nil
    }

    private struct Cache: Codable {
        var etag: String?
        var checkedAt: Date
        var models: [String: Rates]
    }

    private let lock = NSLock()
    private var cache: Cache?
    private let cacheURL: URL
    private var checking = false

    init(cacheURL: URL = CommunityPrices.defaultCacheURL) {
        self.cacheURL = cacheURL
        if let data = try? Data(contentsOf: cacheURL) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            cache = try? decoder.decode(Cache.self, from: data)
        }
    }

    var modelCount: Int { locked { cache?.models.count ?? 0 } }
    var checkedAt: Date? { locked { cache?.checkedAt } }

    /// Rates per million tokens as (input, output, cache read, cache write, long cache write), at this request's context size.
    func rates(for model: String, context: Int64) -> (Double, Double, Double, Double, Double)? {
        guard let rates = locked({ cache?.models[model] }) else { return nil }
        var chosen = rates
        var threshold: Int64 = 0
        for (key, tier) in rates.above ?? [:] {
            guard let size = Self.tokens(key), context > size, size > threshold else { continue }
            threshold = size
            chosen = tier
        }
        let m = 1_000_000.0
        return (chosen.input * m, chosen.output * m, chosen.cacheRead * m, chosen.cacheWrite * m, chosen.cacheWriteLong * m)
    }

    /// Fetches the list when the last check is over an hour old. `completion` runs only when rates changed.
    func checkIfDue(now: Date = Date(), session: URLSession = .shared, completion: @escaping () -> Void) {
        let (due, etag): (Bool, String?) = locked {
            if checking { return (false, nil) }
            if let cache, now.timeIntervalSince(cache.checkedAt) < Self.checkInterval { return (false, nil) }
            checking = true
            return (true, cache?.etag)
        }
        guard due else { return }
        var request = URLRequest(url: Self.sourceURL, timeoutInterval: 30)
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        session.dataTask(with: request) { [weak self] data, response, _ in
            guard let self else { return }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            var changed = false
            self.locked {
                self.checking = false
                if status == 304, var cache = self.cache {
                    cache.checkedAt = now
                    self.cache = cache
                } else if status == 200, let data, let models = Self.parse(data), !models.isEmpty {
                    changed = models != self.cache?.models
                    self.cache = Cache(etag: (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Etag"),
                                       checkedAt: now, models: models)
                } else {
                    return // Offline or a bad payload: keep the last good copy and retry next time.
                }
                self.save()
            }
            if changed { DispatchQueue.main.async(execute: completion) }
        }.resume()
    }

    /// Keeps first-party chat models only (keys without a provider prefix), with the rates this app uses.
    static func parse(_ data: Data) -> [String: Rates]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var models: [String: Rates] = [:]
        for (name, value) in root where !name.contains("/") {
            guard let entry = value as? [String: Any],
                  ["chat", "responses"].contains(entry["mode"] as? String ?? ""),
                  let base = rates(entry, suffix: "") else { continue }
            var result = base
            var above: [String: Rates] = [:]
            for key in entry.keys {
                guard key.hasPrefix("input_cost_per_token_above_"), key.hasSuffix("_tokens") else { continue }
                let suffix = String(key.dropFirst("input_cost_per_token".count))
                let label = String(suffix.dropFirst("_above_".count).dropLast("_tokens".count))
                if let tier = rates(entry, suffix: suffix, fallback: base) { above[label] = tier }
            }
            if !above.isEmpty { result.above = above }
            models[name.lowercased()] = result
        }
        return models
    }

    private static func rates(_ entry: [String: Any], suffix: String, fallback: Rates? = nil) -> Rates? {
        func value(_ key: String) -> Double? { (entry[key + suffix] as? NSNumber)?.doubleValue }
        guard let input = value("input_cost_per_token"),
              let output = value("output_cost_per_token") ?? fallback?.output else { return nil }
        let write = value("cache_creation_input_token_cost") ?? fallback?.cacheWrite ?? input * 1.25
        // Anthropic names the long cache write by 1 hour, OpenAI by 12 hours.
        let longWrite = value("cache_creation_input_token_cost_above_1hr")
            ?? value("cache_creation_input_token_cost_above_12hr")
            ?? fallback?.cacheWriteLong ?? write
        let read = value("cache_read_input_token_cost") ?? fallback?.cacheRead ?? input * 0.1
        return Rates(input: input, output: output, cacheRead: read, cacheWrite: write, cacheWriteLong: longWrite)
    }

    /// "272k" → 272_000, "1m" → 1_000_000.
    static func tokens(_ label: String) -> Int64? {
        let lower = label.lowercased()
        guard let unit = lower.last, let number = Double(lower.dropLast()) else { return nil }
        switch unit {
        case "k": return Int64(number * 1_000)
        case "m": return Int64(number * 1_000_000)
        default: return nil
        }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    /// Caller holds `lock`.
    private func save() {
        guard let cache else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(cache) else { return }
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: cacheURL, options: .atomic)
    }
}
