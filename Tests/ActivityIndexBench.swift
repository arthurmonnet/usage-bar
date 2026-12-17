import Darwin
import Foundation

// Measures one ActivityIndex load + scan against a copy of a real index.
// Usage: activity-index-bench <cache> <legacy-json> <now-epoch> <totals-out>
// Prints sizes, timings and memory. Writes every window total (token metadata only) to <totals-out>.
@main enum ActivityIndexBench {
    static func memory() -> (footprint: UInt64, resident: UInt64, peak: UInt64) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return (info.phys_footprint, info.resident_size, UInt64(usage.ru_maxrss))
    }
    static func mb(_ bytes: UInt64) -> String { String(format: "%.1f MB", Double(bytes) / 1_048_576) }
    static func size(_ path: String) -> UInt64 {
        ((try? FileManager.default.attributesOfItem(atPath: path)[.size]) as? NSNumber)?.uint64Value ?? 0
    }
    static func line(_ label: String, _ total: ActivityTotal) -> String {
        "\(label) tokens=\(total.tokens) cost=\(String(format: "%.6f", total.cost)) unpriced=\(total.unpricedTokens) unknown=\(total.unknownModels.sorted().joined(separator: ","))"
    }

    static func main() {
        let args = CommandLine.arguments
        guard args.count == 5, let epoch = Double(args[3]) else {
            print("usage: activity-index-bench <cache> <legacy-json> <now-epoch> <totals-out>"); exit(2)
        }
        let cache = URL(fileURLWithPath: args[1]), legacy = URL(fileURLWithPath: args[2])
        let now = Date(timeIntervalSince1970: epoch)
        print("before load: index \(mb(size(cache.path))) legacy \(mb(size(legacy.path)))")
        let loadStart = Date()
        #if NEW_INDEX
        let index = ActivityIndex(cacheURL: cache, legacyURL: legacy)
        #else
        let index = ActivityIndex(cacheURL: cache)
        #endif
        let loadTime = Date().timeIntervalSince(loadStart)
        let afterLoad = memory()
        let scanStart = Date()
        let snapshot = autoreleasepool { index.scan(now: now) }
        let scanTime = Date().timeIntervalSince(scanStart)
        let afterScan = memory()
        print(String(format: "load %.2fs, scan+save %.2fs (files read %d, %@ read, issues %d)",
                     loadTime, scanTime, snapshot.filesRead, mb(snapshot.bytesRead), snapshot.issues))
        print("after load: footprint \(mb(afterLoad.footprint)), resident \(mb(afterLoad.resident))")
        print("after scan: footprint \(mb(afterScan.footprint)), resident \(mb(afterScan.resident)), peak resident \(mb(afterScan.peak))")
        print("after save: index \(mb(size(cache.path))) legacy \(mb(size(legacy.path)))")

        var out: [String] = []
        for period in ActivityPeriod.allCases {
            var offset = 0
            while true {
                let window = snapshot.window(period, offset: offset)
                let accounts = Set(window.buckets.flatMap { $0.accounts.keys }).sorted()
                out.append(line("\(period.rawValue)\(offset) all", window.total(nil)))
                for provider in [Provider.claude, .codex] { out.append(line("\(period.rawValue)\(offset) \(provider.rawValue)", window.total(provider))) }
                for account in accounts { out.append(line("\(period.rawValue)\(offset) \(account)", window.total(accountID: account))) }
                out.append(line("\(period.rawValue)\(offset) unassigned", window.unassigned))
                for bucket in window.buckets {
                    out.append(line("\(period.rawValue)\(offset) bucket \(Int(bucket.start.timeIntervalSince1970))", bucket.total(nil)))
                }
                if offset == 0 {
                    print(line("\(period.title):", window.total(nil)))
                    for account in accounts { print(line("  \(account):", window.total(accountID: account))) }
                }
                guard window.hasEarlierPeriod else { break }
                offset += 1
            }
        }
        try? (out.joined(separator: "\n") + "\n").write(toFile: args[4], atomically: true, encoding: .utf8)
    }
}
