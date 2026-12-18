import Foundation
import CoreGraphics

/// The 5-hour and weekly windows, for every provider whose plan has them.
enum UsagePresentation {
    static func windows(_ usage: ProviderUsage?, provider: Provider) -> [UsageWindow] {
        [sessionWindow(usage, provider: provider), weeklyWindow(usage, provider: provider)].compactMap { $0 }
    }

    /// The 5-hour window, when the plan has one. Antigravity's are Gemini's.
    static func sessionWindow(_ usage: ProviderUsage?, provider: Provider) -> UsageWindow? {
        window(usage, provider: provider, minutes: 300)
    }

    static func weeklyWindow(_ usage: ProviderUsage?, provider: Provider) -> UsageWindow? {
        window(usage, provider: provider, minutes: 10_080)
    }

    private static func window(_ usage: ProviderUsage?, provider: Provider, minutes: Int) -> UsageWindow? {
        usage?.windows.first {
            $0.durationMinutes == minutes && (provider != .antigravity || isGeminiWindow($0))
        }
    }

    /// True when a plan reports usage but has no 5h limit (e.g. Claude Ultra), so the slot is omitted, not shown as unknown.
    static func hasNoSessionLimit(_ usage: ProviderUsage?, provider: Provider) -> Bool {
        guard let usage, !usage.windows.isEmpty else { return false }
        return sessionWindow(usage, provider: provider) == nil
    }

    static let claudeSignInRequired = SignInReason.claude
    static let antigravitySignInRequired = SignInReason.antigravity

    /// A signed-out account, as opposed to a temporary failure.
    static func needsSignIn(_ state: UsageState?) -> Bool {
        guard case .unavailable(let reason) = state else { return false }
        return reason == claudeSignInRequired || reason == antigravitySignInRequired
    }

    static func isGeminiWindow(_ window: UsageWindow) -> Bool {
        window.label.hasPrefix("Gemini Models · ")
    }

    /// Even consumption over the provider's actual window, never a forecast from token counts.
    static func pace(_ window: UsageWindow, now: Date = Date()) -> Double? {
        guard let reset = window.resetsAt, let minutes = window.durationMinutes, minutes > 0,
              reset > now else { return nil }
        let duration = Double(minutes) * 60
        let remaining = reset.timeIntervalSince(now)
        guard remaining <= duration else { return nil }
        return max(0, min(100, (1 - remaining / duration) * 100))
    }

    static func reset(_ window: UsageWindow, now: Date = Date()) -> String {
        guard let date = window.resetsAt else { return "Reset time unavailable" }
        let seconds = date.timeIntervalSince(now)
        guard seconds > 0 else { return "Reset due · refresh to update" }
        let minutes = max(1, Int(ceil(seconds / 60)))
        if minutes >= 1_440 { return "Resets in \(minutes / 1_440)d \((minutes % 1_440) / 60)h" }
        if minutes >= 60 {
            let rest = minutes % 60
            return "Resets in \(minutes / 60)h" + (rest == 0 ? "" : " \(rest)m")
        }
        return "Resets in \(minutes)m"
    }
}

/// How numbers read: used or left, and whether the menu bar carries the 5-hour limit.
struct UsageDisplay: Equatable {
    var showsSession = true
    var showsRemaining = false
    /// The 5-hour rows in the panel, separate from the menu bar.
    var panelShowsSession = true
    /// The collapsed "Other limits" list under each account in the panel.
    var panelShowsOtherLimits = false
    /// The activity stats at the bottom of the panel.
    var panelShowsActivity = true

    static let sessionKey = "menu-bar-shows-session"
    static let remainingKey = "shows-remaining"
    static let panelSessionKey = "panel-shows-session"
    static let otherLimitsKey = "panel-shows-other-limits"
    static let activityKey = "panel-shows-activity"

    static func load(_ defaults: UserDefaults = .standard) -> UsageDisplay {
        UsageDisplay(showsSession: defaults.object(forKey: sessionKey) as? Bool ?? true,
                     showsRemaining: defaults.bool(forKey: remainingKey),
                     panelShowsSession: defaults.object(forKey: panelSessionKey) as? Bool ?? true,
                     panelShowsOtherLimits: defaults.bool(forKey: otherLimitsKey),
                     panelShowsActivity: defaults.object(forKey: activityKey) as? Bool ?? true)
    }

    func save(_ defaults: UserDefaults = .standard) {
        defaults.set(showsSession, forKey: Self.sessionKey)
        defaults.set(showsRemaining, forKey: Self.remainingKey)
        defaults.set(panelShowsSession, forKey: Self.panelSessionKey)
        defaults.set(panelShowsOtherLimits, forKey: Self.otherLimitsKey)
        defaults.set(panelShowsActivity, forKey: Self.activityKey)
    }

    /// The share shown: what's used, or what's left.
    func value(_ window: UsageWindow) -> Double {
        let used = max(0, min(100, window.usedPercent))
        return showsRemaining ? 100 - used : used
    }

    func text(_ window: UsageWindow) -> String { String(format: "%.0f%%", value(window)) }

    /// The pace marker sits on the same scale as the bar.
    func marker(_ pace: Double) -> Double { showsRemaining ? 100 - pace : pace }

    var word: String { showsRemaining ? "left" : "used" }

    /// The panel's rows: 5-hour ones only when wanted, and never all of them away.
    func panelWindows(_ windows: [UsageWindow]) -> [UsageWindow] {
        guard !panelShowsSession else { return windows }
        let longer = windows.filter { $0.durationMinutes != 300 }
        return longer.isEmpty ? windows : longer
    }
}

/// Uses screen coordinates, including displays with negative origins.
enum PanelPlacement {
    static func belowMenuBar(_ frame: CGRect, anchor: CGRect, visible: CGRect) -> CGRect {
        var placed = frame
        placed.origin.y = min(anchor.minY, visible.maxY) - 2 - frame.height
        placed.origin.x = min(max(frame.minX, visible.minX), max(visible.minX, visible.maxX - frame.width))
        return placed
    }
}
