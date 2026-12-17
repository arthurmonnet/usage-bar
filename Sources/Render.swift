import AppKit

enum Render {
    static func color(_ percent: Double) -> NSColor {
        if percent >= 90 { return .systemRed }
        if percent >= 70 { return .systemOrange }
        return .systemGreen
    }

    private static func drawBar(_ percent: Double, in rect: NSRect) {
        let radius = rect.height / 2
        NSColor.tertiaryLabelColor.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        let clamped = min(max(percent, 0), 100)
        let width = max(rect.height, rect.width * CGFloat(clamped) / 100)
        color(clamped).setFill()
        NSBezierPath(roundedRect: NSRect(x: rect.minX, y: rect.minY, width: width,
                                       height: rect.height).intersection(rect),
                     xRadius: radius, yRadius: radius).fill()
    }

    static func countdown(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "" }
        let difference = Int(date.timeIntervalSince(now))
        if difference <= 0 { return "due" }
        if difference >= 86_400 { return "\((difference + 43_200) / 86_400)d" }
        if difference >= 1_800 { return "\((difference + 1_800) / 3_600)h" }
        return "\(max(1, difference / 60))m"
    }

    /// Visible empty-state glyph for first run / no accounts — template so it follows menu-bar tint.
    static func emptyStatusIcon() -> NSImage {
        let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let text = NSAttributedString(string: "Usage", attributes: [
            .font: font,
            .foregroundColor: NSColor.black,
        ])
        let size = text.size()
        let image = NSImage(size: NSSize(width: ceil(size.width) + 2, height: 18), flipped: false) { rect in
            text.draw(at: NSPoint(x: 1, y: (rect.height - size.height) / 2))
            return true
        }
        image.isTemplate = true
        return image
    }

    static func statusText(usage: ProviderUsage?, stale: Bool) -> NSImage {
        let windows = usage?.windows.prefix(2).map { $0 } ?? []
        if windows.isEmpty {
            return emptyStatusIcon()
        }

        let font = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium)
        let dim: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]

        func line(_ window: UsageWindow) -> NSAttributedString {
            let result = NSMutableAttributedString()
            let label = window.durationMinutes == 300 ? "S" : window.shortLabel
            result.append(NSAttributedString(string: "\(label):", attributes: dim))
            let valueColor: NSColor = window.usedPercent >= 90 ? .systemRed
                : window.usedPercent >= 70 ? .systemOrange : .labelColor
            result.append(NSAttributedString(string: String(format: "%.0f%%", window.usedPercent),
                attributes: [.font: font, .foregroundColor: valueColor]))
            let reset = countdown(window.resetsAt)
            if !reset.isEmpty { result.append(NSAttributedString(string: "/\(reset)", attributes: dim)) }
            if stale { result.append(NSAttributedString(string: "~", attributes: dim)) }
            return result
        }

        let lines = windows.map(line)
        let textWidth = ceil(lines.map { $0.size().width }.max() ?? 8) + 1
        let image = NSImage(size: NSSize(width: textWidth, height: 21), flipped: false) { _ in
            if lines.count == 1 {
                lines[0].draw(at: NSPoint(x: 0, y: 5.5))
            } else {
                lines[0].draw(at: NSPoint(x: 0, y: 10.5))
                lines[1].draw(at: NSPoint(x: 0, y: 0.5))
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    static func sessionResetFraction(_ window: UsageWindow?, now: Date = Date()) -> Double? {
        guard let window, window.durationMinutes == 300,
              let elapsed = UsagePresentation.pace(window, now: now) else { return nil }
        return 1 - elapsed / 100
    }

    static func claudeSessionIcon(_ window: UsageWindow?, now: Date = Date()) -> NSImage {
        let logo = ProviderIcon.image(.claude)
        let remaining = sessionResetFraction(window, now: now)
        let image = NSImage(size: NSSize(width: 22, height: 22), flipped: false) { _ in
            if let remaining {
                let track = NSBezierPath(ovalIn: NSRect(x: 1, y: 1, width: 20, height: 20))
                track.lineWidth = 1
                NSColor.black.withAlphaComponent(0.2).setStroke()
                track.stroke()
                let arc = NSBezierPath()
                arc.lineWidth = 1
                arc.lineCapStyle = .round
                arc.appendArc(withCenter: NSPoint(x: 11, y: 11), radius: 10,
                              startAngle: 90, endAngle: 90 - 360 * remaining, clockwise: true)
                NSColor.black.setStroke()
                arc.stroke()
            }
            logo.draw(in: NSRect(x: 4, y: 4, width: 14, height: 14))
            return true
        }
        image.isTemplate = true
        return image
    }

    /// One line, template-tinted by macOS for the actual menu-bar background.
    static func statusSummary(_ entries: [(provider: Provider, state: UsageState?)],
                              now: Date = Date()) -> NSImage {
        let text = NSMutableAttributedString()
        for (index, entry) in entries.enumerated() {
            if index > 0 { text.append(NSAttributedString(string: "    ")) }
            let attachment = NSTextAttachment()
            if entry.provider == .claude {
                let session = UsagePresentation.statusWindow(entry.state?.usage, provider: .claude)
                attachment.image = claudeSessionIcon(session, now: now)
                attachment.bounds = NSRect(x: 0, y: -6, width: 22, height: 22)
            } else {
                attachment.image = ProviderIcon.image(entry.provider)
                attachment.bounds = NSRect(x: 0, y: -3, width: 16, height: 16)
            }
            text.append(NSAttributedString(attachment: attachment))
            let noSession = UsagePresentation.hasNoSessionLimit(entry.state?.usage, provider: entry.provider)
            let stale = entry.state?.isStale == true ? "~" : ""
            if !noSession {
                let window = UsagePresentation.statusWindow(entry.state?.usage, provider: entry.provider)
                let value = window.map { String(format: "%.0f%%", $0.usedPercent) } ?? "—"
                text.append(NSAttributedString(string: " \(value)\(stale)", attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
                    .foregroundColor: NSColor.black,
                ]))
            }
            if entry.provider == .claude {
                let weekly = entry.state?.usage?.windows.first { $0.durationMinutes == 10_080 }
                let value = weekly.map { String(format: "%.0f%%", $0.usedPercent) } ?? "—"
                if !noSession { text.append(separator()) }
                text.append(NSAttributedString(string: "\(noSession ? " " : "")\(value)\(stale)", attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
                    .foregroundColor: NSColor.black,
                ]))
            }
        }
        let size = text.size()
        let image = NSImage(size: NSSize(width: ceil(size.width) + 2, height: 22), flipped: false) { rect in
            text.draw(at: NSPoint(x: 1, y: (rect.height - size.height) / 2))
            return true
        }
        image.isTemplate = true
        return image
    }

    /// The hairline between the 5-hour and weekly values: thinner and fainter than a typed "|".
    private static func separator() -> NSAttributedString {
        let image = NSImage(size: NSSize(width: 13, height: 11), flipped: false) { _ in
            NSColor.black.withAlphaComponent(0.35).setFill()
            NSBezierPath(roundedRect: NSRect(x: 6, y: 0.5, width: 1, height: 10), xRadius: 0.5, yRadius: 0.5).fill()
            return true
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = NSRect(x: 0, y: -1, width: 13, height: 11)
        return NSAttributedString(attachment: attachment)
    }

    static func gaugeImage(_ percent: Double) -> NSImage {
        let image = NSImage(size: NSSize(width: 36, height: 7), flipped: false) { rect in
            drawBar(percent, in: rect)
            return true
        }
        image.isTemplate = false
        return image
    }

    static func resetText(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "" }
        if date <= now { return "refresh due" }
        let formatter = DateFormatter()
        let nearTerm = date.timeIntervalSince(now) < 22 * 3_600
        formatter.dateFormat = nearTerm ? "h:mma" : "EEE ha"
        return formatter.string(from: nearTerm ? date : date.addingTimeInterval(1_800)).lowercased()
    }

    static func shortTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    static func accountTitle(profile: AccountProfile, state: UsageState?) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        result.append(NSAttributedString(string: profile.name, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
        ]))

        let regular: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
        ]
        let dim: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph,
        ]

        func gauge(_ window: UsageWindow) -> NSAttributedString {
            let label = window.durationMinutes == 300 ? "5h"
                : window.durationMinutes == 10_080 ? "wk" : window.shortLabel.lowercased()
            let line = NSMutableAttributedString(string: "\(label) ", attributes: dim)
            let attachment = NSTextAttachment()
            attachment.image = gaugeImage(window.usedPercent)
            attachment.bounds = CGRect(x: 0, y: 0.5, width: 36, height: 7)
            line.append(NSAttributedString(attachment: attachment))
            line.append(NSAttributedString(string: String(format: " %.0f%%", window.usedPercent), attributes: regular))
            let reset = resetText(window.resetsAt)
            if !reset.isEmpty { line.append(NSAttributedString(string: " \(reset)", attributes: dim)) }
            return line
        }

        result.append(NSAttributedString(string: "\n", attributes: dim))
        switch state {
        case .fresh(let usage), .stale(let usage, _):
            for (index, window) in usage.windows.enumerated() {
                if index > 0 { result.append(NSAttributedString(string: "   ·   ", attributes: dim)) }
                result.append(gauge(window))
            }
            if case .stale(_, let reason) = state {
                let note = reason == "Token expired" ? "Token expired — refreshing…" : reason
                result.append(NSAttributedString(string: "\nCached data — \(note)", attributes: dim))
            }
        case .unavailable(let reason):
            result.append(NSAttributedString(string: reason, attributes: dim))
        case nil:
            result.append(NSAttributedString(string: "Loading…", attributes: dim))
        }
        return result
    }
}
