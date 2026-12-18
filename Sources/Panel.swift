import AppKit
import SwiftUI

struct PanelEntry: Identifiable {
    let profile: AccountProfile
    let state: UsageState?
    var id: String { profile.id }
}

final class PanelModel: ObservableObject {
    @Published var entries: [PanelEntry] = []
    @Published var workspaces: [UsageWorkspace] = []
    @Published var menuWorkspaceID = WorkspaceStore.selected()
    @Published var display = UsageDisplay.load()
    @Published var refreshing = false
    @Published var lastRefresh: Date?
    @Published var activity: ActivitySnapshot?
    @Published var activityReading = false
    @Published var selectedPeriod = ActivityPeriod(rawValue: UserDefaults.standard.string(forKey: "activity-period") ?? "D") ?? .day {
        didSet { UserDefaults.standard.set(selectedPeriod.rawValue, forKey: "activity-period") }
    }
    /// Settings replace the usage view while this is set.
    @Published var editing: AccountSetup?
    @Published var signingIn: [String: SignInSession] = [:]
    var refresh: () -> Void = {}
    var settings: () -> Void = {}
    var finishSettings: (_ save: Bool) -> Void = { _ in }
    var checkForUpdates: () -> Void = {}
    /// Fresh: as on first launch, from what's on this Mac.
    var setUpAgain: (_ fresh: Bool) -> Void = { _ in }
    var signIn: (AccountProfile) -> Void = { _ in }
    var quit: () -> Void = {}
    var selectMenuWorkspace: (String) -> Void = { _ in }
    var layoutChanged: () -> Void = {}
}

enum ProviderIcon {
    /// The provider's mark as a template, for the menu bar and other monochrome places.
    static func image(_ provider: Provider) -> NSImage {
        let name: String
        switch provider {
        case .claude: name = "claude"
        case .codex: name = "codex"
        case .antigravity: name = "antigravity"
        case .grok, .kimi: name = "openai"
        }
        let image = Bundle.main.url(forResource: name, withExtension: "png")
            .flatMap { NSImage(contentsOf: $0) } ?? NSImage(size: NSSize(width: 18, height: 18))
        image.isTemplate = true
        return image
    }

    /// The provider's own full-color mark, for tiles. Nil when the bundle doesn't carry it.
    static func brand(_ provider: Provider) -> NSImage? {
        let name: String
        switch provider {
        case .claude: name = "claude-color"
        case .codex: name = "codex-color"
        case .antigravity: name = "antigravity-color"
        case .grok, .kimi: return nil
        }
        return Bundle.main.url(forResource: name, withExtension: "png").flatMap { NSImage(contentsOf: $0) }
    }

    /// Each brand's main color: Claude's clay, Codex's indigo, Antigravity's blue.
    static func tint(_ provider: Provider) -> NSColor {
        switch provider {
        case .claude: return NSColor(srgbRed: 0.851, green: 0.467, blue: 0.341, alpha: 1)
        case .codex: return NSColor(srgbRed: 0.361, green: 0.42, blue: 1, alpha: 1)
        case .antigravity: return NSColor(srgbRed: 0.192, green: 0.525, blue: 1, alpha: 1)
        case .grok, .kimi: return NSColor(srgbRed: 0.063, green: 0.639, blue: 0.498, alpha: 1)
        }
    }

    /// The tinted icon at a fixed point size, for places that draw images at their own size (menus).
    static func panelImage(_ provider: Provider, size: CGFloat) -> NSImage {
        let source = panelImage(provider)
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            source.draw(in: rect)
            return true
        }
    }

    /// The full-color brand mark where there is one, else the template mark in the brand's color.
    static func panelImage(_ provider: Provider) -> NSImage {
        if let brand = brand(provider) { return brand }
        let source = image(provider)
        let tint = tint(provider)
        let colored = NSImage(size: source.size, flipped: false) { rect in
            source.draw(in: rect)
            tint.setFill()
            rect.fill(using: .sourceIn)
            return true
        }
        colored.isTemplate = false
        return colored
    }
}

enum ActivityMetric: String, CaseIterable {
    case tokens = "Tokens"
    case cost = "$"

    func value(_ total: ActivityTotal) -> Double {
        self == .tokens ? Double(total.tokens) : total.cost
    }

    func axisLabel(_ value: Double) -> String {
        if self == .tokens {
            return ActivityTotal(tokens: Int64(value)).tokenText
                .replacingOccurrences(of: #"\.0([BMK])$"#, with: "$1", options: .regularExpression)
        }
        if value >= 1000 { return String(format: "$%.1fK", value / 1000) }
        return String(format: value.rounded() == value ? "$%.0f" : "$%.2f", value)
    }

    func detail(_ total: ActivityTotal) -> String {
        self == .tokens ? total.tokenText + " tokens" : total.costText
    }
}

/// Keep the existing rows at the top if SwiftUI and AppKit lay out on different frames.
struct PanelTopLayout: Layout {
    static let measuringHeight: CGFloat = 10_000

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let natural = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let height = proposal.height ?? Self.measuringHeight
        return CGSize(width: natural.width, height: height < Self.measuringHeight ? height : natural.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                             proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

struct UsagePanel: View {
    @ObservedObject var model: PanelModel
    @State private var activityExpanded: Bool
    @State private var periodOffset: Int
    @State private var metric: ActivityMetric
    @State private var collapsedWorkspaces = Set(UserDefaults.standard.stringArray(forKey: "collapsed-workspaces") ?? [])
    @State private var expandedExtraLimits = Set<String>()

    init(model: PanelModel, activityExpanded: Bool = false, periodOffset: Int = 0, metric: ActivityMetric = .tokens) {
        self.model = model
        _activityExpanded = State(initialValue: activityExpanded)
        _periodOffset = State(initialValue: periodOffset)
        _metric = State(initialValue: metric)
    }

    var body: some View {
        if let setup = model.editing {
            PanelTopLayout {
                SettingsPanel(setup: setup, done: model.finishSettings, checkForUpdates: model.checkForUpdates,
                              setUpAgain: model.setUpAgain, layoutChanged: model.layoutChanged,
                              plans: Dictionary(model.entries.compactMap { entry in
                                  entry.state?.usage?.plan.map { ("\(entry.profile.provider.rawValue):\(entry.profile.homePath ?? "")",
                                                                  $0.replacingOccurrences(of: "Claude ", with: "")) }
                              }, uniquingKeysWith: { first, _ in first }))
                    .padding(18)
                    .frame(width: 360)
            }
            .clipped()
            .background(Color(nsColor: .windowBackgroundColor))
        } else {
            usageBody
        }
    }

    private var usageBody: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            PanelTopLayout {
                VStack(alignment: .leading, spacing: 20) {
                    if model.workspaces.isEmpty {
                        ForEach(model.entries) { entry in
                            provider(entry, now: context.date)
                        }
                    } else {
                        ForEach(Array(model.workspaces.enumerated()), id: \.element.id) { index, workspace in
                            workspaceSection(workspace, now: context.date)
                        }
                    }
                    if model.display.panelShowsActivity {
                        Divider().opacity(0.6)
                        activitySection
                    }
                    HStack(spacing: 10) {
                        if model.workspaces.count > 1 { menuBarPicker }
                        Text(updated(now: context.date))
                            .font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1).fixedSize()
                        Spacer(minLength: 0)
                        action("Refresh", symbol: "arrow.clockwise", model.refresh)
                            .disabled(model.refreshing)
                            .keyboardShortcut("r")
                        action("Settings", symbol: "gearshape", model.settings)
                            .keyboardShortcut(",")
                        action("Quit Usage Bar", symbol: "power", model.quit)
                            .keyboardShortcut("q")
                    }
                }
                .padding(18)
                .frame(width: 360)
            }
            .clipped()
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }

    /// Which group the menu bar shows, picked where the numbers are.
    private var menuBarPicker: some View {
        Menu {
            Picker("Menu bar", selection: Binding(get: { model.menuWorkspaceID },
                                                  set: { model.selectMenuWorkspace($0) })) {
                ForEach(model.workspaces, id: \.id) { workspace in
                    Text(workspace.name).tag(workspace.id)
                }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: {
            Text(model.workspaces.first { $0.id == model.menuWorkspaceID }?.name ?? "Menu bar")
        }
        .menuStyle(.borderlessButton).controlSize(.small).fixedSize()
        .help("Choose the group shown in the menu bar")
        .accessibilityLabel("Menu bar group")
    }

    private func provider(_ entry: PanelEntry, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 8) {
                Image(nsImage: ProviderIcon.panelImage(entry.profile.provider))
                    .renderingMode(.original)
                    .resizable().frame(width: 18, height: 18).accessibilityHidden(true)
                Text(entry.profile.provider == .claude ? "Claude" : "Codex")
                    .font(.system(size: 15, weight: .medium))
            }
            let windows = model.display.panelWindows(UsagePresentation.windows(entry.state?.usage, provider: entry.profile.provider))
            ForEach(windows, id: \.durationMinutes) { window in
                quota(window, provider: entry.profile.provider, now: now)
            }
            if let note = statusNote(entry.state, empty: windows.isEmpty) {
                Text(note).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if UsagePresentation.needsSignIn(entry.state) { signedOutRow(entry, group: nil) }
        }
    }

    private func workspaceSection(_ workspace: UsageWorkspace, now: Date) -> some View {
        let expanded = !collapsedWorkspaces.contains(workspace.id)
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                if expanded { collapsedWorkspaces.insert(workspace.id) }
                else { collapsedWorkspaces.remove(workspace.id) }
                UserDefaults.standard.set(Array(collapsedWorkspaces), forKey: "collapsed-workspaces")
                model.layoutChanged()
            } label: {
                HStack(spacing: 5) {
                    Text(workspace.name).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.secondary)
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 7.5, weight: .medium)).foregroundStyle(.tertiary)
                    Spacer()
                    if model.menuWorkspaceID == workspace.id {
                        Image(systemName: "menubar.rectangle").font(.system(size: 10)).foregroundStyle(.tertiary)
                            .help("Shown in the menu bar").accessibilityLabel("Shown in the menu bar")
                    }
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel((expanded ? "Collapse " : "Expand ") + workspace.name)
            if expanded {
                ForEach(workspace.profiles, id: \.id) { profile in
                    if let entry = model.entries.first(where: { $0.id == profile.id }) {
                        if UsagePresentation.needsSignIn(entry.state) {
                            signedOutRow(entry, group: workspace.name)
                        } else {
                            compactProvider(entry, group: workspace.name, now: now)
                        }
                    }
                }
            }
        }
    }

    /// The account's label, after the provider, when it differs from its group's name.
    private func title(_ profile: AccountProfile, group: String?) -> String {
        let provider = profile.provider == .claude ? "Claude" : profile.provider.title
        guard let group, profile.name.caseInsensitiveCompare(group) != .orderedSame else { return provider }
        return "\(provider) · \(profile.name)"
    }

    /// A quiet row instead of empty bars: who is signed out, and one button to fix it.
    private func signedOutRow(_ entry: PanelEntry, group: String?) -> some View {
        let provider = entry.profile.provider
        let label = entry.profile.name
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(nsImage: ProviderIcon.panelImage(provider))
                    .renderingMode(.original).resizable().frame(width: 14, height: 14)
                    .grayscale(1).opacity(0.5).accessibilityHidden(true)
                Text("\(provider == .claude ? "Claude" : provider.title) · \(label)")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 6)
                if model.signingIn[entry.id] == nil {
                    Button("Sign in") { model.signIn(entry.profile) }
                        .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(Color.accentColor)
                        .help(signInHelp(provider))
                }
            }
            Group {
                if let session = model.signingIn[entry.id] {
                    SessionStatus(session: session, compact: true)
                } else {
                    Text("Signed out · usage paused").font(.system(size: 10)).foregroundStyle(.tertiary)
                }
            }
            .frame(height: 22, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    private func compactProvider(_ entry: PanelEntry, group: String? = nil, now: Date) -> some View {
        let usage = entry.state?.usage
        let provider = entry.profile.provider
        let primary = (usage?.windows ?? []).filter { window in
            switch provider {
            case .antigravity: return UsagePresentation.isGeminiWindow(window)
            case .claude: return window.durationMinutes == 300 || window.label == "Weekly"
            default: return window.durationMinutes == 300 || window.label == "Weekly" || window.label == "Monthly credit limit"
            }
        }
        let extra = (usage?.windows ?? []).filter { window in !primary.contains(window) }
            .filter { model.display.panelShowsSession || $0.durationMinutes != 300 }
        let shown = model.display.panelWindows(primary)
        let expanded = expandedExtraLimits.contains(entry.id)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(nsImage: ProviderIcon.panelImage(entry.profile.provider))
                    .renderingMode(.original).resizable().frame(width: 14, height: 14).accessibilityHidden(true)
                Text(title(entry.profile, group: group))
                    .font(.system(size: 13, weight: .medium)).lineLimit(1)
                Spacer()
                let plan = usage?.plan?.replacingOccurrences(of: "Claude ", with: "") ?? ""
                let credits = usage?.resetCredits.map { " · \($0) resets" } ?? ""
                Text(plan + credits).font(.system(size: 10)).foregroundStyle(.tertiary)
            }
            ForEach(Array(shown.enumerated()), id: \.offset) { _, window in
                compactQuota(window, provider: entry.profile.provider, now: now)
            }
            if let note = statusNote(entry.state, empty: shown.isEmpty) {
                Text(note).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.display.panelShowsOtherLimits, !extra.isEmpty {
                Button {
                    if expanded { expandedExtraLimits.remove(entry.id) }
                    else { expandedExtraLimits.insert(entry.id) }
                    model.layoutChanged()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 8))
                        Text("Other limits").font(.system(size: 10))
                    }.foregroundStyle(.secondary)
                }.buttonStyle(.plain)
                if expanded {
                    ForEach(Array(extra.enumerated()), id: \.offset) { _, window in
                        compactQuota(window, provider: entry.profile.provider, now: now)
                    }
                }
            }
        }
    }

    private func compactQuota(_ window: UsageWindow, provider: Provider, now: Date) -> some View {
        let pace = UsagePresentation.pace(window, now: now)
        let reset = UsagePresentation.reset(window, now: now)
            .replacingOccurrences(of: "Resets in ", with: "")
            .replacingOccurrences(of: "Reset time unavailable", with: "—")
            .replacingOccurrences(of: "Reset due · refresh to update", with: "Due")
        return HStack(spacing: 8) {
            Text(window.shortLabel == "W" ? "Week" : window.shortLabel)
                .frame(width: provider == .antigravity ? 100 : 43, alignment: .leading).lineLimit(1)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.07)).frame(height: 3)
                    Capsule().fill(Self.barFill(window))
                        .frame(width: geometry.size.width * model.display.value(window) / 100, height: 3)
                    if let pace {
                        Rectangle().fill(Color.primary.opacity(0.3)).frame(width: 1, height: 8)
                            .offset(x: max(0, geometry.size.width * model.display.marker(pace) / 100 - 0.5))
                    }
                }.frame(height: 22)
            }
            Text(model.display.text(window))
                .frame(width: 32, alignment: .trailing).foregroundStyle(.primary)
            Text(reset).frame(width: 49, alignment: .trailing).lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(.tertiary)
        }
        .frame(height: 22)
        .font(.system(size: 10)).monospacedDigit().foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(window.label + String(format: ", %.0f percent ", model.display.value(window)) + model.display.word)
        .help(UsagePresentation.reset(window, now: now) + (pace.map { String(format: " · Pace %.0f%%", $0) } ?? ""))
    }

    private var activitySection: some View {
        let window = model.activity?.window(model.selectedPeriod, offset: periodOffset)
        let title = window?.title ?? model.selectedPeriod.title
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button {
                    activityExpanded.toggle()
                    model.layoutChanged()
                } label: {
                    HStack(spacing: 5) {
                        Text(title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.secondary)
                        Image(systemName: activityExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 7.5, weight: .medium)).foregroundStyle(.tertiary)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(activityExpanded ? "Hide activity chart" : "Show activity chart")
                .accessibilityLabel(activityExpanded ? "Hide activity chart, " + title : "Show activity chart, " + title)
                Spacer()
                ActivitySegments("Activity period", options: ActivityPeriod.allCases,
                                 selection: model.selectedPeriod, label: \.rawValue, description: \.title) {
                    model.selectedPeriod = $0
                    navigate(to: 0)
                }
                .frame(width: 126, height: 22, alignment: .trailing)
            }.padding(.bottom, 2)
            ForEach(model.entries.filter { $0.profile.provider == .claude || $0.profile.provider == .codex }.sorted {
                $0.profile.provider == $1.profile.provider ? $0.profile.name < $1.profile.name
                    : $0.profile.provider.rawValue < $1.profile.provider.rawValue
            }) { entry in
                activityRow(entry.profile.provider, window: window, title: title,
                            accountID: model.workspaces.isEmpty ? nil : entry.id,
                            label: model.workspaces.isEmpty ? nil :
                                (entry.profile.provider == .claude ? "Claude" : "Codex") + " · " + entry.profile.name)
            }
            if !model.workspaces.isEmpty, (window?.unassigned.tokens ?? 0) > 0 {
                activityRow(nil, window: window, title: title, label: "Unknown account", unassigned: true)
            }
            activityRow(nil, window: window, title: title).padding(.top, 2)
            if activityExpanded {
                Divider().padding(.top, 8).padding(.bottom, 3)
                HStack {
                    HStack(spacing: 4) {
                        action("Previous period", symbol: "chevron.left") { navigate(to: periodOffset + 1) }
                            .disabled(window?.hasEarlierPeriod != true)
                        Button(title) { navigate(to: 0) }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                            .disabled(periodOffset == 0)
                            .help("Return to the current period")
                            .accessibilityHint("Returns to the current period")
                        action("Next period", symbol: "chevron.right") { navigate(to: periodOffset - 1) }
                            .disabled(periodOffset == 0)
                    }
                    Spacer()
                    ActivitySegments("Chart metric", options: ActivityMetric.allCases,
                                     selection: metric, label: \.rawValue,
                                     description: { $0 == .tokens ? "Tokens" : "Estimated API cost in USD" }) {
                        metric = $0
                        model.layoutChanged()
                    }
                    .frame(width: 108, height: 22)
                }
                if let window {
                    ActivityChart(window: window, metric: metric)
                } else {
                    Text("Reading local activity…").font(.system(size: 11)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 95)
                }
            }
        }
    }

    private func navigate(to offset: Int) {
        periodOffset = offset
        model.layoutChanged()
    }

    private func activityRow(_ provider: Provider?, window: ActivityWindow?, title: String,
                             accountID: String? = nil, label: String? = nil, unassigned: Bool = false) -> some View {
        let total = provider == nil && !unassigned
        let value = unassigned ? window?.unassigned : accountID.map { window?.total(accountID: $0) } ?? window?.total(provider)
        return HStack(spacing: 12) {
            HStack(spacing: 6) {
                Circle().fill(provider.map { Color(nsColor: ProviderIcon.tint($0)) } ?? .clear)
                    .frame(width: 6, height: 6).accessibilityHidden(true)
                Text(label ?? (total ? "Total" : provider == .claude ? "Claude" : "Codex"))
                    .foregroundStyle(total ? .primary : .secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(value?.tokenText ?? "—")
                .frame(width: 64, alignment: .trailing)
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                if let value, value.unpricedTokens > 0, value.unpricedTokens < value.tokens {
                    Text("≥").foregroundStyle(.secondary)
                }
                Text(value.map { value in
                    value.tokens > 0 && value.unpricedTokens == value.tokens ? "—"
                        : value.costText.replacingOccurrences(of: "≥", with: "")
                            .replacingOccurrences(of: " est.", with: "")
                } ?? "—")
            }.frame(width: 100, alignment: .trailing)
        }
        .font(.system(size: 12, weight: total ? .medium : .regular))
        .monospacedDigit()
        .frame(height: 22)
        .help(value.map { title + " · " + (unassigned ? "Local records have missing or conflicting account identities. Included in Total. " : "") + $0.help
            + ((model.activity?.issues ?? 0) > 0 ? " Some local files could not be read; totals may be incomplete." : "")
        } ?? "Reading local activity…")
    }

    private func quota(_ window: UsageWindow, provider: Provider, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(window.durationMinutes == 300 ? "5-hour limit" : "Weekly limit")
                Spacer()
                Text(model.display.text(window) + (model.display.showsRemaining ? " left" : ""))
                    .fontWeight(.medium).monospacedDigit()
            }.font(.system(size: 13))
            let pace = UsagePresentation.pace(window, now: now)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.07)).frame(height: 5)
                    Capsule().fill(Self.barFill(window))
                        .frame(width: geometry.size.width * model.display.value(window) / 100, height: 5)
                    if let pace {
                        Rectangle().fill(Color.secondary).frame(width: 1, height: 11)
                            .offset(x: max(0, geometry.size.width * model.display.marker(pace) / 100 - 0.5))
                    }
                }.frame(height: 11)
            }.frame(height: 11)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Usage")
                .accessibilityValue(String(format: "%.0f percent ", model.display.value(window)) + model.display.word)
            HStack {
                Text(UsagePresentation.reset(window, now: now))
                Spacer()
                if let pace {
                    Text(String(format: "Pace %.0f%%", pace))
                        .help("Even consumption over this window. The marker moves toward 100% as reset approaches.")
                }
            }.font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    /// Neutral until a limit gets close, then amber, then red.
    static func barFill(_ window: UsageWindow) -> Color {
        switch window.usedPercent {
        case 90...: return Color(nsColor: .systemRed)
        case 75...: return Color(nsColor: .systemOrange)
        default: return Color.primary.opacity(0.5)
        }
    }

    private func action(_ label: String, symbol: String, _ callback: @escaping () -> Void) -> some View {
        Button(action: callback) { Image(systemName: symbol).font(.system(size: 12)).frame(width: 20, height: 20) }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .help(label).accessibilityLabel(label)
    }

    private func statusNote(_ state: UsageState?, empty: Bool) -> String? {
        if UsagePresentation.needsSignIn(state) { return nil }
        switch state {
        case .stale(_, let reason): return "Cached usage · \(reason)"
        case .unavailable(let reason): return reason
        case nil: return "Checking usage…"
        case .fresh: return empty ? "Usage limit unavailable" : nil
        }
    }

    private func updated(now: Date) -> String {
        if model.refreshing { return "Refreshing…" }
        guard let date = model.lastRefresh else { return "Checking usage…" }
        let minutes = Int(now.timeIntervalSince(date) / 60)
        return minutes < 1 ? "Updated just now" : "Updated \(minutes)m ago"
    }
}

private struct ActivityChart: View {
    let window: ActivityWindow
    let metric: ActivityMetric
    private let plotHeight: CGFloat = 76

    var body: some View {
        let peak = window.buckets.map { metric.value($0.total(nil)) }.max() ?? 0
        let unit = pow(10, floor(log10(max(peak, metric == .tokens ? 2 : 0.02))))
        let ceiling = ceil(max(peak, unit) / unit * 2) / 2 * unit
        let total = window.total(nil)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .trailing) {
                    Text(metric.axisLabel(ceiling))
                    Spacer(minLength: 0)
                    Text(metric.axisLabel(ceiling / 2))
                    Spacer(minLength: 0)
                    Text(metric.axisLabel(0))
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: 37, height: plotHeight + 10, alignment: .trailing)
                .offset(y: -5)
                .accessibilityHidden(true)
                VStack(spacing: 4) {
                    plot(ceiling: ceiling, total: total)
                    if window.period == .week {
                        HStack(spacing: 0) {
                            ForEach(window.buckets) { bucket in
                                Text(String(window.calendar.component(.day, from: bucket.start)))
                                    .frame(maxWidth: .infinity)
                            }
                        }.accessibilityHidden(true)
                    } else {
                        HStack {
                            Text(tick(window.buckets.first?.start ?? window.start))
                            Spacer()
                            if window.buckets.count > 1 {
                                Text(tick(window.buckets[window.buckets.count / 2].start))
                                Spacer()
                                Text(tick(window.buckets.last?.start ?? window.lastDay))
                            }
                        }.accessibilityHidden(true)
                    }
                }
            }
            if metric == .cost && total.unpricedTokens > 0 && total.unpricedTokens < total.tokens {
                Text("≥ Partial estimate").padding(.leading, 43)
                    .help("Some models have no bundled price. Bars show the known cost.")
            }
        }
        .font(.system(size: 10))
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .padding(.top, 3)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(metric == .tokens ? "Token usage chart" : "Estimated API cost chart")
    }

    private func plot(ceiling: Double, total: ActivityTotal) -> some View {
        ZStack {
            VStack {
                Divider()
                Spacer(minLength: 0)
                Divider()
                Spacer(minLength: 0)
                Divider()
            }.accessibilityHidden(true)
            if total.tokens == 0 {
                Text("No recorded activity")
            } else if metric == .cost && total.unpricedTokens == total.tokens {
                Text("Cost unavailable")
            } else {
                GeometryReader { geometry in
                    let width = geometry.size.width / CGFloat(max(1, window.buckets.count))
                    HStack(alignment: .bottom, spacing: 0) {
                        ForEach(window.buckets) { bucket in
                            bar(bucket, ceiling: ceiling, width: width)
                        }
                    }
                }
            }
        }.frame(height: plotHeight)
    }

    private func bar(_ bucket: ActivityBucket, ceiling: Double, width: CGFloat) -> some View {
        let claude = bucket.total(.claude)
        let codex = bucket.total(.codex)
        let label = "\(tick(bucket.start)) · Claude \(metric.detail(claude)) · Codex \(metric.detail(codex))"
        return VStack(spacing: 0) {
            ForEach([Provider.codex, .claude], id: \.self) { provider in
                let height = plotHeight * metric.value(bucket.total(provider)) / ceiling
                if height > 0 {
                    Rectangle().fill(Color(nsColor: ProviderIcon.tint(provider)))
                        .frame(height: height)
                }
            }
        }
        .frame(width: min(24, width * 0.72))
        .clipShape(RoundedRectangle(cornerRadius: min(3, width * 0.18)))
        .frame(width: width, height: plotHeight, alignment: .bottom)
        .contentShape(Rectangle())
        .help(label)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }

    private func tick(_ date: Date) -> String {
        var style = window.period == .day
            ? Date.FormatStyle().hour()
            : Date.FormatStyle().month(.abbreviated).day()
        style.locale = Locale(identifier: "en_US")
        style.timeZone = window.calendar.timeZone
        return date.formatted(style)
    }
}

private struct ActivitySegments<Option: Hashable>: View {
    let title: String
    let options: [Option]
    let selection: Option
    let label: (Option) -> String
    let description: (Option) -> String
    let select: (Option) -> Void

    init(_ title: String, options: [Option], selection: Option,
         label: @escaping (Option) -> String, description: @escaping (Option) -> String,
         select: @escaping (Option) -> Void) {
        self.title = title
        self.options = options
        self.selection = selection
        self.label = label
        self.description = description
        self.select = select
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let selected = option == selection
                Button { select(option) } label: {
                    Text(label(option))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(selected ? .primary : .secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.11))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(description(option))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(description(option))
            }
        }
        .padding(2)
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}
