import AppKit

@main
enum RenderTests {
    static func require(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else {
            FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
            exit(1)
        }
    }

    static func main() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        require(Render.countdown(now.addingTimeInterval(-1), now: now) == "due",
                "Past status-bar resets should be marked due")
        require(Render.resetText(now.addingTimeInterval(-1), now: now) == "refresh due",
                "Past menu resets should ask for a refresh")

        let profile = AccountProfile(id: "kimi:test", provider: .kimi, name: "Kimi",
            homePath: "/tmp/kimi", usesCurrentHome: false)
        let usage = ProviderUsage(windows: [UsageWindow(label: "5 hours", shortLabel: "5h",
            usedPercent: 100, resetsAt: now.addingTimeInterval(-1), durationMinutes: 300)], fetchedAt: now)
        let rendered = Render.accountTitle(profile: profile,
            state: .stale(usage, "Sign in to Kimi Code again")).string
        require(rendered.contains("Cached data — Sign in to Kimi Code again"),
                "Stale usage should be clearly labelled as cached")

        for (seconds, fraction) in [(14_400.0, 0.8), (7_200, 0.4), (1_200, 1.0 / 15)] {
            let window = UsageWindow(label: "5 hours", shortLabel: "5h", usedPercent: 15,
                resetsAt: now.addingTimeInterval(seconds), durationMinutes: 300)
            require(abs(Render.sessionResetFraction(window, now: now)! - fraction) < 0.00001,
                    "The arc must show remaining time, independently of quota consumption")
        }
        require(Render.sessionResetFraction(nil, now: now) == nil, "No arc without an active session")
        require(Render.sessionResetFraction(usage.windows[0], now: now) == nil,
                "An expired session must not retain an arc")
        let weekly = UsageWindow(label: "Weekly", shortLabel: "W", usedPercent: 42,
            resetsAt: now.addingTimeInterval(7_200), durationMinutes: 10_080)
        require(Render.sessionResetFraction(weekly, now: now) == nil, "Never use the weekly window for the session arc")
        print("Render tests passed")
    }
}
