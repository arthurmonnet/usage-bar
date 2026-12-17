import Foundation
import CoreGraphics

/// The weekly Codex window and the two Claude windows chosen for this personal build.
enum UsagePresentation {
    static func windows(_ usage: ProviderUsage?, provider: Provider) -> [UsageWindow] {
        let durations = provider == .codex ? [10_080] : [300, 10_080]
        return durations.compactMap { duration in usage?.windows.first { $0.durationMinutes == duration } }
    }

    static func statusWindow(_ usage: ProviderUsage?, provider: Provider) -> UsageWindow? {
        let duration = provider == .claude ? 300 : 10_080
        return usage?.windows.first {
            $0.durationMinutes == duration && (provider != .antigravity || isGeminiWindow($0))
        }
    }

    /// True when a Claude plan reports usage but has no 5h limit (e.g. Ultra), so the slot is omitted, not shown as unknown.
    static func hasNoSessionLimit(_ usage: ProviderUsage?, provider: Provider) -> Bool {
        guard provider == .claude, let usage, !usage.windows.isEmpty else { return false }
        return !usage.windows.contains { $0.durationMinutes == 300 }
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

/// Uses screen coordinates, including displays with negative origins.
enum PanelPlacement {
    static func belowMenuBar(_ frame: CGRect, anchor: CGRect, visible: CGRect) -> CGRect {
        var placed = frame
        placed.origin.y = min(anchor.minY, visible.maxY) - 2 - frame.height
        placed.origin.x = min(max(frame.minX, visible.minX), max(visible.minX, visible.maxX - frame.width))
        return placed
    }
}
