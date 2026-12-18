import Foundation
import CoreGraphics

@main enum PresentationTests {
    static func require(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() { fatalError(message) }
    }
    static func main() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        func window(_ duration: Int, remaining: Double, used: Double = 20) -> UsageWindow {
            UsageWindow(label: "Window", shortLabel: "W", usedPercent: used,
                resetsAt: now.addingTimeInterval(remaining), durationMinutes: duration)
        }
        let session = window(300, remaining: 3_600)
        let weekly = window(10_080, remaining: 3 * 86_400, used: 61)
        let data = ProviderUsage(windows: [session, weekly], fetchedAt: now)
        require(abs(UsagePresentation.pace(session, now: now)! - 80) < 0.001, "5h pace uses elapsed time")
        require(abs(UsagePresentation.pace(weekly, now: now)! - 400.0/7) < 0.001, "Weekly pace uses the full seven-day window")
        require(UsagePresentation.pace(window(300, remaining: -1), now: now) == nil, "Expired windows must not show a current pace")
        require(UsagePresentation.pace(window(300, remaining: 20_000), now: now) == nil, "Impossible reset dates must not create misleading markers")
        require(UsagePresentation.windows(data, provider: .codex) == [session, weekly], "Codex shows its 5h window when its plan has one")
        require(UsagePresentation.weeklyWindow(data, provider: .codex) == weekly, "Codex weekly usage is the 7-day window")
        require(UsagePresentation.sessionWindow(data, provider: .claude) == session, "The 5h slot uses the 5h window")
        let gemini = UsageWindow(label: "Gemini Models · Week", shortLabel: "Gemini · Week",
                                 usedPercent: 25, resetsAt: weekly.resetsAt, durationMinutes: 10_080)
        let antigravity = ProviderUsage(windows: [weekly, session, gemini], fetchedAt: now)
        require(UsagePresentation.weeklyWindow(antigravity, provider: .antigravity) == gemini,
                "Antigravity menu bar must use Gemini weekly usage even if another weekly quota appears first")
        let weeklyOnly = ProviderUsage(windows: [weekly], fetchedAt: now)
        require(UsagePresentation.sessionWindow(weeklyOnly, provider: .claude) == nil, "Never mislabel weekly usage as 5h")
        require(UsagePresentation.hasNoSessionLimit(weeklyOnly, provider: .claude), "A Claude plan without a 5h limit hides the 5h slot")
        require(!UsagePresentation.hasNoSessionLimit(data, provider: .claude), "A Claude plan with a 5h limit keeps the 5h slot")
        require(!UsagePresentation.hasNoSessionLimit(nil, provider: .claude), "Missing usage stays shown as unknown, not hidden")
        require(UsagePresentation.hasNoSessionLimit(weeklyOnly, provider: .codex), "Any plan without a 5h limit hides the 5h slot")
        require(UsagePresentation.windows(data, provider: .codex).map(\.durationMinutes) == UsagePresentation.windows(data, provider: .claude).map(\.durationMinutes),
                "Codex shows its 5h window when its plan has one")
        require(UsagePresentation.needsSignIn(.unavailable(UsagePresentation.claudeSignInRequired)), "Signed-out Claude offers sign-in")
        require(UsagePresentation.needsSignIn(.unavailable(UsagePresentation.antigravitySignInRequired)), "Signed-out Antigravity offers sign-in")
        require(!UsagePresentation.needsSignIn(.unavailable("Claude usage timed out")), "A timeout is not a sign-out")
        require(!UsagePresentation.needsSignIn(nil), "Unknown state is not a sign-out")
        require(UsagePresentation.windows(weeklyOnly, provider: .codex).count == 1, "A weekly-only plan must not gain a synthetic session limit")
        let visible = CGRect(x: 0, y: 40, width: 1440, height: 836)
        let anchor = CGRect(x: 1200, y: 876, width: 131, height: 24)
        let badFrame = CGRect(x: 1100, y: 550, width: 360, height: 400)
        let placed = PanelPlacement.belowMenuBar(badFrame, anchor: anchor, visible: visible)
        require(placed.maxY == 874, "Panel top must sit below the menu bar, never under it")
        require(placed.minY >= visible.minY && placed.maxX <= visible.maxX, "Panel must fit on the status item's screen")
        let grown = PanelPlacement.belowMenuBar(CGRect(origin: placed.origin, size: CGSize(width: 360, height: 480)), anchor: anchor, visible: visible)
        require(grown.maxY == placed.maxY, "A growing panel must keep its top edge anchored")
        let otherScreen = CGRect(x: -1920, y: -300, width: 1920, height: 1056)
        let otherAnchor = CGRect(x: -180, y: 756, width: 131, height: 24)
        let other = PanelPlacement.belowMenuBar(badFrame, anchor: otherAnchor, visible: otherScreen)
        require(other.maxY < otherAnchor.minY && other.maxX <= 0, "Placement must respect secondary screens with negative origins")
        // Used or left, on the same scale for values and the pace marker.
        let shown = UsageWindow(label: "Weekly", shortLabel: "W", usedPercent: 23, resetsAt: nil, durationMinutes: 10_080)
        var display = UsageDisplay()
        require(display.text(shown) == "23%" && display.marker(40) == 40, "Usage reads as used by default")
        display.showsRemaining = true
        require(display.text(shown) == "77%" && display.marker(40) == 60 && display.word == "left", "Left flips values and the marker")
        let over = UsageWindow(label: "Weekly", shortLabel: "W", usedPercent: 130, resetsAt: nil, durationMinutes: 10_080)
        require(display.value(over) == 0, "Nothing is left past a limit")
        let suite = UserDefaults(suiteName: "usage-bar-display-test-\(UUID().uuidString)")!
        require(UsageDisplay.load(suite) == UsageDisplay(), "Defaults show the 5-hour limit, as used")
        let chosen = UsageDisplay(showsSession: false, showsRemaining: true, panelShowsSession: false,
                                  panelShowsOtherLimits: true, panelShowsActivity: false)
        chosen.save(suite)
        require(UsageDisplay.load(suite) == chosen, "Choices persist")
        let fiveHour = UsageWindow(label: "5 hours", shortLabel: "5h", usedPercent: 10, resetsAt: nil, durationMinutes: 300)
        let quiet = UsageDisplay(panelShowsSession: false)
        require(quiet.panelWindows([fiveHour, shown]) == [shown], "The panel can hide 5-hour rows")
        require(quiet.panelWindows([fiveHour]) == [fiveHour], "A 5-hour-only account keeps its row")

        print("Presentation tests passed")
    }
}
