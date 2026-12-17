import AppKit
import SwiftUI

/// First launch, in the same sheet as Canvas Review's onboarding: soft lights over a dot grid, a
/// picture across the top, the words and one card under it, and a footer that stays put while the
/// steps slide past each other.
struct OnboardingView: View {
    enum Step: Int, Comparable {
        case welcome, accounts, add, groups
        static func < (a: Step, b: Step) -> Bool { a.rawValue < b.rawValue }
        var dot: Int { self == .welcome ? 0 : self == .groups ? 2 : 1 }
    }

    static let size = CGSize(width: 480, height: 520)

    @ObservedObject var setup: AccountSetup
    /// Latest usage per account folder ("claude:/Users/…"), for the menu bar preview.
    var preview: [String: String] = [:]
    var finish: (_ applied: Bool) -> Void
    @State var step: Step = .welcome
    @State private var forward = true
    @StateObject private var draft = AddDraft()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    private var ui: OnbPalette { OnbPalette(scheme) }

    var body: some View {
        ZStack(alignment: .top) {
            ui.panel
            Aurora(step: step).environment(\.onbPalette, ui)
            ZStack {
                Group {
                    switch step {
                    case .welcome: welcome
                    case .accounts: accounts
                    case .add: add
                    case .groups: groups
                    }
                }
                .padding(.horizontal, 40)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .id(step)
                .transition(transition)
            }
            .frame(height: Self.size.height - 76)
            .clipped()
            VStack { Spacer(); footer }
            closeButton
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .environment(\.onbPalette, ui)
        .foregroundStyle(ui.text)
        .clipped()
    }

    private var transition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(insertion: .offset(x: forward ? 40 : -40).combined(with: .opacity),
                           removal: .offset(x: forward ? -40 : 40).combined(with: .opacity))
    }

    private func go(_ next: Step) {
        forward = next > step
        withAnimation(.spring(response: 0.5, dampingFraction: 0.92)) { step = next }
    }

    // MARK: - Steps

    private var welcome: some View {
        StepLayout(hero: { WelcomeDemo() }) {
            VStack(spacing: 0) {
                Text("Welcome to Usage Bar").font(.system(size: 12)).foregroundStyle(ui.text2).rise(1)
                    .padding(.bottom, 6)
                title("Your AI limits, in the menu bar").rise(1)
                lede("Claude, Codex and Antigravity usage for every account on this Mac. Your logins never leave it.").rise(2)
            }
        }
    }

    private var accounts: some View {
        let shown = setup.items
        return StepLayout(hero: { AccountsHero(items: shown) }) {
            VStack(spacing: 0) {
                title(shown.isEmpty ? "Add your first account" : shown.count == 1 ? "We found 1 account" : "We found \(shown.count) accounts").rise(1)
                lede(shown.isEmpty ? "Usage Bar shows the limits of the accounts you add." : "Name each one the way you think about it.").rise(2)
                if !shown.isEmpty {
                    OnbCard {
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                                    OnbRow(divider: index > 0) { accountRow(item) }
                                }
                            }
                        }
                        .frame(maxHeight: 210)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 18).rise(3)
                }
                Button { go(.add) } label: {
                    Label("Add another account", systemImage: "plus")
                }
                .buttonStyle(OnbTextButton(small: true))
                .padding(.top, 8).rise(4)
            }
        }
        .onAppear { setup.refreshStatus() }
    }

    private func accountRow(_ item: AccountSetup.Item) -> some View {
        let session = setup.signingIn[item.id]
        return HStack(spacing: 12) {
            BrandTile(provider: item.provider, size: 30, muted: !item.enabled)
            VStack(alignment: .leading, spacing: 1) {
                if let index = setup.binding(item.id) {
                    InlineNameField(placeholder: "Label", text: $setup.items[index].label, size: 13.5, weight: .semibold)
                }
                AccountMeta(item: item, session: session)
            }
            .opacity(item.enabled ? 1 : 0.45)
            Spacer(minLength: 8)
            if item.enabled, item.signedIn == false {
                if session == nil {
                    Button("Sign in…") { setup.signIn(item.id) }
                        .buttonStyle(OnbChipButton())
                        .help(signInHelp(item.provider))
                }
            } else if let index = setup.binding(item.id) {
                Toggle("Show \(item.label)", isOn: $setup.items[index].enabled.animation(.easeOut(duration: 0.2)))
                    .toggleStyle(OnbSwitch()).labelsHidden()
            }
        }
    }

    private var add: some View {
        StepLayout(hero: { ProvidersHero(selected: draft.provider) }) {
            VStack(spacing: 0) {
                title("Add an account").rise(1)
                lede("Each account gets its own profile, so you stay signed in to all of them.").rise(2)
                AddFields(setup: setup, draft: draft).padding(.top, 18).rise(3)
                AddHint(setup: setup, draft: draft).padding(.top, 10).rise(4)
            }
        }
    }

    private var groups: some View {
        StepLayout(hero: { MenuBarHero(profiles: menuBarPreview) }) {
            VStack(spacing: 0) {
                title("Choose what the menu bar shows").rise(1)
                lede("Groups keep accounts side by side. One group sits in the menu bar.").rise(2)
                OnbCard {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(setup.groups.enumerated()), id: \.element.id) { index, group in
                                OnbRow(divider: index > 0, minHeight: 56, inset: 14) { groupRow(group) }
                            }
                        }
                    }
                    .frame(maxHeight: 190)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 18).rise(3)
                HStack(spacing: 14) {
                    Button { withAnimation(.easeOut(duration: 0.2)) { _ = setup.addGroup() } } label: {
                        Label("New group", systemImage: "plus")
                    }
                    .buttonStyle(OnbTextButton(small: true))
                    HStack(spacing: 7) {
                        Text("Open at login").font(.system(size: 12)).foregroundStyle(ui.text2)
                        Toggle("Open at login", isOn: $setup.openAtLogin).toggleStyle(OnbSwitch(small: true)).labelsHidden()
                    }
                }
                .padding(.top, 8).rise(4)
            }
        }
    }

    private var menuBarPreview: [(Provider, String)] {
        guard let group = setup.groups.first(where: { $0.id == setup.menuBarGroup }) else { return [] }
        return setup.items(in: group).map { item in
            (item.provider, preview["\(item.provider.rawValue):\(item.home)"] ?? "—")
        }
    }

    private func groupRow(_ group: AccountSetup.Group) -> some View {
        let selected = setup.menuBarGroup == group.id
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                if let index = setup.groups.firstIndex(where: { $0.id == group.id }) {
                    InlineNameField(placeholder: "Group name", text: $setup.groups[index].name, size: 13.5, weight: .semibold)
                }
                FlowChips(items: setup.items(in: group), groups: setup.groups, current: group.id) { id, target in
                    withAnimation(.easeOut(duration: 0.2)) { setup.move(id, to: target) }
                }
            }
            .padding(.vertical, 10)
            Spacer(minLength: 8)
            Toggle("Show \(group.name) in the menu bar", isOn: Binding(
                get: { selected },
                set: { on in if on { withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { setup.menuBarGroup = group.id } } }))
                .toggleStyle(OnbSwitch()).labelsHidden()
                .help(selected ? "\(group.name) is in the menu bar" : "Show \(group.name) in the menu bar")
        }
    }

    // MARK: - Type

    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: 22, weight: .semibold)).tracking(-0.45)
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
    }

    private func lede(_ text: String) -> some View {
        Text(text).font(.system(size: 13.5)).foregroundStyle(ui.text2).lineSpacing(2.5)
            .multilineTextAlignment(.center).frame(maxWidth: 360).fixedSize(horizontal: false, vertical: true)
            .padding(.top, 8)
    }

    // MARK: - Chrome

    private var closeButton: some View {
        HStack {
            Spacer()
            Button { draft.session?.stop(); finish(false) } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).frame(width: 26, height: 26)
            }
            .buttonStyle(OnbCloseButton())
            .help("Close")
            .accessibilityLabel("Close")
        }
        .padding(.top, 12).padding(.trailing, 12)
    }

    private var footer: some View {
        ZStack {
            OnbDots(count: 3, index: step.dot) { page in
                go(page == 0 ? .welcome : page == 1 ? .accounts : .groups)
            }
            HStack(spacing: 10) {
                if step == .welcome {
                    Button("Skip") { finish(false) }.buttonStyle(OnbTextButton())
                } else {
                    Button { back() } label: { Image(systemName: "arrow.left").font(.system(size: 13, weight: .medium)) }
                        .buttonStyle(OnbRoundButton())
                        .keyboardShortcut(.leftArrow, modifiers: [.command])
                        .help("Back")
                        .accessibilityLabel("Back")
                }
                Spacer()
                primary.id(step).transition(.opacity.combined(with: .offset(y: 3)))
            }
        }
        .padding(.horizontal, 24)
        .frame(height: 76)
    }

    @ViewBuilder private var primary: some View {
        switch step {
        case .welcome:
            Button { go(.accounts) } label: { OnbLabel("Get started", arrow: true) }
                .buttonStyle(OnbPrimaryButton()).keyboardShortcut(.defaultAction)
        case .accounts:
            Button { go(.groups) } label: { OnbLabel("Continue", arrow: true) }
                .buttonStyle(OnbPrimaryButton()).keyboardShortcut(.defaultAction)
                .disabled(!setup.items.contains(where: \.enabled))
        case .add:
            AddPrimary(setup: setup, draft: draft) { go(.accounts) }
        case .groups:
            Button { finish(true) } label: { OnbLabel("Finish", arrow: false) }
                .buttonStyle(OnbPrimaryButton()).keyboardShortcut(.defaultAction)
        }
    }

    private func back() {
        switch step {
        case .welcome: break
        case .accounts: go(.welcome)
        case .add: draft.reset(); go(.accounts)
        case .groups: go(.accounts)
        }
    }
}

// MARK: - Add account

/// The add step's form, held above it so its action can sit in the footer.
final class AddDraft: ObservableObject {
    @Published var provider: Provider = .claude
    @Published var label = ""
    @Published var session: SignInSession?

    func reset() {
        session?.stop()
        session = nil
        label = ""
    }

    var providerSignIn: String {
        provider == .claude ? "Claude" : provider == .codex ? "ChatGPT" : "Google"
    }

    func start(_ setup: AccountSetup, done: @escaping () -> Void) {
        guard session == nil, !(provider == .antigravity && setup.hasAntigravity) else { return }
        let name = label.trimmingCharacters(in: .whitespaces)
        let chosen = provider
        let folder = setup.newHome(chosen, label: name.isEmpty ? "account" : name)
        let new = SignInSession(provider: chosen, home: folder)
        new.onSignedIn = { [weak self] in
            _ = setup.addAccount(chosen, label: name.isEmpty ? (chosen == .claude ? "Claude" : chosen.title) : name,
                                 home: folder, signedIn: true)
            self?.session = nil
            self?.label = ""
            done()
        }
        session = new
        new.start()
    }
}

private struct AddFields: View {
    @ObservedObject var setup: AccountSetup
    @ObservedObject var draft: AddDraft
    @FocusState private var labelFocused: Bool
    @Environment(\.onbPalette) private var ui

    var body: some View {
        OnbCard {
            VStack(spacing: 0) {
                OnbField("Service") {
                    HStack(spacing: 0) {
                        ForEach(WorkspaceStore.setupProviders, id: \.self) { option in
                            segment(option)
                        }
                    }
                    .padding(2)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ui.field))
                }
                OnbField("Label", divider: true, focused: labelFocused) {
                    TextField(draft.provider == .antigravity ? "Personal" : "Side projects", text: $draft.label)
                        .textFieldStyle(.plain).font(.system(size: 13.5))
                        .focused($labelFocused)
                        .disabled(draft.session != nil)
                        .onSubmit { draft.start(setup) {} }
                }
                OnbField("Profile", divider: true) {
                    HStack(spacing: 7) {
                        Text(profile).font(.system(size: 13.5)).lineLimit(1).truncationMode(.middle)
                        Text("·").foregroundStyle(ui.text2)
                        Text(draft.provider == .antigravity ? "Shared on this Mac" : "New profile")
                            .font(.system(size: 12)).foregroundStyle(ui.text2).fixedSize()
                    }
                }
            }
        }
        .onAppear { labelFocused = true }
    }

    private var profile: String {
        if draft.provider == .antigravity { return "~/.gemini" }
        let name = draft.label.trimmingCharacters(in: .whitespaces)
        return WorkspaceStore.tildePath(setup.newHome(draft.provider, label: name.isEmpty ? "account" : name))
    }

    private func segment(_ option: Provider) -> some View {
        let selected = draft.provider == option
        return Button {
            guard draft.session == nil else { return }
            withAnimation(.easeOut(duration: 0.18)) { draft.provider = option }
        } label: {
            HStack(spacing: 5) {
                Image(nsImage: ProviderIcon.panelImage(option)).renderingMode(.original).resizable().frame(width: 12, height: 12)
                Text(option == .claude ? "Claude" : option.title).font(.system(size: 12.5, weight: .medium))
            }
            .padding(.horizontal, 10).frame(height: 24)
            .foregroundStyle(selected ? ui.text : ui.text2)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(selected ? ui.control : .clear)
                .shadow(color: .black.opacity(selected ? 0.08 : 0), radius: 1, y: 0.5)
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(selected ? ui.edge : .clear, lineWidth: 0.5)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Under the form: the wait for the browser, or what the choice means.
private struct AddHint: View {
    @ObservedObject var setup: AccountSetup
    @ObservedObject var draft: AddDraft
    @Environment(\.onbPalette) private var ui

    var body: some View {
        Group {
            if let session = draft.session {
                SessionHint(session: session)
            } else {
                Text(draft.provider == .antigravity
                     ? (setup.hasAntigravity ? "Antigravity keeps one Google account per Mac, and it's already added."
                        : "Antigravity keeps one Google account per Mac.")
                     : "Sign-in opens in your browser. The account shows up here once you're in.")
                    .font(.system(size: 12)).foregroundStyle(ui.text2).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: 380)
    }
}

private struct SessionHint: View {
    @ObservedObject var session: SignInSession
    @Environment(\.onbPalette) private var ui

    var body: some View {
        switch session.phase {
        case .failed(let message):
            HStack(spacing: 6) {
                Text(message).font(.system(size: 12)).foregroundStyle(Color.red).lineLimit(2)
                Button("Try again") { session.start() }.buttonStyle(OnbTextButton(small: true))
            }
        default:
            HStack(spacing: 6) {
                Text("Finish signing in, in your browser").font(.system(size: 12)).foregroundStyle(ui.warn)
                Button("Open again") { session.openAgain() }.buttonStyle(OnbTextButton(small: true))
            }
        }
    }
}

private struct AddPrimary: View {
    @ObservedObject var setup: AccountSetup
    @ObservedObject var draft: AddDraft
    var done: () -> Void

    var body: some View {
        Button { draft.start(setup, done: done) } label: {
            HStack(spacing: 7) {
                if draft.session != nil {
                    OnbSpinner()
                    Text("Waiting")
                } else {
                    Text("Sign in with \(draft.providerSignIn)")
                    Image(systemName: "arrow.right").font(.system(size: 12, weight: .semibold))
                }
            }
        }
        .buttonStyle(OnbPrimaryButton())
        .keyboardShortcut(.defaultAction)
        .disabled(draft.provider == .antigravity && setup.hasAntigravity)
        .allowsHitTesting(draft.session == nil)
    }
}

// MARK: - Account rows

/// The account's state in words under its name: the service, then what to do about it.
private struct AccountMeta: View {
    let item: AccountSetup.Item
    let session: SignInSession?
    @Environment(\.onbPalette) private var ui

    var body: some View {
        HStack(spacing: 5) {
            Text(item.providerName).foregroundStyle(ui.text2)
            Text("·").foregroundStyle(ui.text2)
            if let session {
                SessionMeta(session: session)
            } else if !item.enabled {
                Text("Off").foregroundStyle(ui.text2)
            } else if item.signedIn == true {
                Text(item.plan.map { "Signed in · \($0)" } ?? "Signed in").foregroundStyle(ui.ok)
            } else if item.signedIn == false {
                Text("Sign-in required").foregroundStyle(ui.warn)
            } else {
                Text(item.provider == .antigravity ? "Google account" : item.folder).foregroundStyle(ui.text2)
            }
        }
        .font(.system(size: 12))
        .lineLimit(1)
    }
}

private struct SessionMeta: View {
    @ObservedObject var session: SignInSession
    @Environment(\.onbPalette) private var ui

    var body: some View {
        switch session.phase {
        case .failed: Text("Sign-in didn't finish").foregroundStyle(Color.red)
        case .signedIn: Text("Signed in").foregroundStyle(ui.ok)
        default:
            HStack(spacing: 5) {
                OnbSpinner(size: 9).foregroundStyle(ui.warn)
                Text("Finish signing in, in your browser").foregroundStyle(ui.warn)
            }
        }
    }
}

// MARK: - Heroes

/// The menu bar with Usage Bar's item, and its panel dropping open under it.
private struct WelcomeDemo: View {
    @Environment(\.onbPalette) private var ui
    @State private var open = false
    @State private var filled = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "applelogo").font(.system(size: 11.5)).foregroundStyle(ui.text2)
                Spacer()
                HStack(spacing: 10) {
                    item(.claude, "14%", "23%")
                    item(.codex, "41%", nil)
                }
                .padding(.horizontal, 8).frame(height: 20)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(ui.text.opacity(open ? 0.1 : 0)))
                Image(systemName: "wifi").font(.system(size: 10.5, weight: .medium)).foregroundStyle(ui.text2)
                Text("10:41").font(.system(size: 11.5, weight: .medium)).foregroundStyle(ui.text2)
            }
            .padding(.horizontal, 14).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ui.glass)
                .shadow(color: .black.opacity(0.05), radius: 6, y: 2))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(ui.edge, lineWidth: 0.5))
            HStack {
                Spacer()
                VStack(alignment: .leading, spacing: 9) {
                    bar("Claude · Work", "5h", 0.14, .claude)
                    bar("Claude · Work", "Weekly", 0.23, .claude)
                    bar("Codex · Work", "Weekly", 0.41, .codex)
                }
                .padding(12)
                .frame(width: 210)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(ui.glass)
                    .shadow(color: .black.opacity(0.08), radius: 14, y: 6))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(ui.edge, lineWidth: 0.5))
                .padding(.trailing, 36)
                .opacity(open ? 1 : 0)
                .offset(y: open ? 0 : -6)
                .scaleEffect(open ? 1 : 0.97, anchor: .topTrailing)
            }
            .padding(.top, 6)
        }
        .padding(.horizontal, 22)
        .onAppear {
            withAnimation(.spring(response: 0.5, dampingFraction: 0.85).delay(0.45)) { open = true }
            withAnimation(.easeOut(duration: 0.9).delay(0.7)) { filled = true }
        }
    }

    private func item(_ provider: Provider, _ first: String, _ second: String?) -> some View {
        HStack(spacing: 4) {
            Image(nsImage: ProviderIcon.panelImage(provider)).renderingMode(.original).resizable().frame(width: 11, height: 11)
            UsageValues(text: second.map { "\(first) | \($0)" } ?? first, size: 11.5)
        }
    }

    private func bar(_ name: String, _ window: String, _ value: Double, _ provider: Provider) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(name).font(.system(size: 10.5, weight: .semibold))
                Text(window).font(.system(size: 10.5)).foregroundStyle(ui.text2)
                Spacer()
                Text("\(Int(value * 100))%").font(.system(size: 10.5, weight: .medium)).monospacedDigit().foregroundStyle(ui.text2)
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(ui.field)
                    Capsule().fill(Color(nsColor: ProviderIcon.tint(provider)))
                        .frame(width: max(4, proxy.size.width * (filled ? value : 0)))
                }
            }
            .frame(height: 4)
        }
    }
}

/// Usage Bar at the top, the services found on this Mac under it, each with its state.
private struct AccountsHero: View {
    let items: [AccountSetup.Item]
    @Environment(\.onbPalette) private var ui
    @State private var shown = false

    private var providers: [Provider] {
        let all = items.map(\.provider)
        let present = WorkspaceStore.setupProviders.filter(all.contains)
        return present.isEmpty ? WorkspaceStore.setupProviders : present
    }

    var body: some View {
        let spread: CGFloat = 92
        let list = providers
        ZStack {
            Canvas { context, size in
                let top = CGPoint(x: size.width / 2, y: 44)
                for index in list.indices {
                    let x = size.width / 2 + (CGFloat(index) - CGFloat(list.count - 1) / 2) * spread
                    var path = Path()
                    path.move(to: top)
                    path.addCurve(to: CGPoint(x: x, y: 76), control1: CGPoint(x: top.x, y: 62), control2: CGPoint(x: x, y: 56))
                    context.stroke(path, with: .color(ui.accent.opacity(0.35)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: [2, 3]))
                }
            }
            .opacity(shown ? 1 : 0)
            AppIconView(size: 52).offset(y: -26)
            HStack(spacing: spread - 44) {
                ForEach(Array(list.enumerated()), id: \.offset) { index, provider in
                    BrandTile(provider: provider, size: 44)
                        .overlay(alignment: .bottomTrailing) { badge(provider) }
                        .opacity(shown ? 1 : 0)
                        .offset(y: shown ? 0 : 6)
                        .animation(.spring(response: 0.5, dampingFraction: 0.8).delay(0.25 + Double(index) * 0.07), value: shown)
                }
            }
            .offset(y: 34)
        }
        .frame(height: 132)
        .onAppear { withAnimation(.easeOut(duration: 0.5).delay(0.2)) { shown = true } }
    }

    @ViewBuilder private func badge(_ provider: Provider) -> some View {
        let mine = items.filter { $0.provider == provider && $0.enabled }
        if !mine.isEmpty {
            let ready = mine.allSatisfy { $0.signedIn != false }
            Circle().fill(ui.panel).frame(width: 17, height: 17)
                .overlay(Circle().fill(ready ? ui.okBg : ui.warnBg).padding(1.5))
                .overlay(Image(systemName: ready ? "checkmark" : "lock.fill").font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(ready ? ui.ok : ui.warn))
                .offset(x: 5, y: 5)
        }
    }
}

/// The three services, the chosen one forward.
private struct ProvidersHero: View {
    let selected: Provider
    @State private var shown = false

    var body: some View {
        HStack(spacing: 22) {
            ForEach(WorkspaceStore.setupProviders, id: \.self) { provider in
                let on = provider == selected
                BrandTile(provider: provider, size: on ? 60 : 44)
                    .opacity(on ? 1 : 0.45)
                    .saturation(on ? 1 : 0.4)
                    .shadow(color: Color(nsColor: ProviderIcon.tint(provider)).opacity(on ? 0.3 : 0), radius: 14, y: 6)
            }
        }
        .animation(.spring(response: 0.42, dampingFraction: 0.78), value: selected)
        .frame(height: 132)
        .opacity(shown ? 1 : 0)
        .offset(y: shown ? 0 : 6)
        .onAppear { withAnimation(.spring(response: 0.5, dampingFraction: 0.85).delay(0.1)) { shown = true } }
    }
}

/// The menu bar as it will read, with the chosen group's accounts.
private struct MenuBarHero: View {
    let profiles: [(Provider, String)]
    @Environment(\.onbPalette) private var ui
    @State private var shown = false

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "applelogo").font(.system(size: 13)).foregroundStyle(ui.text2)
            Text("Finder").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(ui.text2)
            Spacer()
            HStack(spacing: 12) {
                if profiles.isEmpty {
                    Text("No accounts in this group").font(.system(size: 12)).foregroundStyle(ui.text2)
                }
                ForEach(Array(profiles.enumerated()), id: \.offset) { _, entry in
                    HStack(spacing: 4) {
                        Image(nsImage: ProviderIcon.panelImage(entry.0)).renderingMode(.original).resizable().frame(width: 12, height: 12)
                        UsageValues(text: entry.1, size: 12.5)
                    }
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 9).frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(ui.accent.opacity(0.12)))
            .animation(.spring(response: 0.4, dampingFraction: 0.8), value: profiles.map(\.1))
            Image(systemName: "wifi").font(.system(size: 11, weight: .medium)).foregroundStyle(ui.text2)
            Text("10:41").font(.system(size: 12, weight: .medium)).foregroundStyle(ui.text2)
        }
        .padding(.horizontal, 14).frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ui.glass)
            .shadow(color: .black.opacity(0.06), radius: 12, y: 4))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(ui.edge, lineWidth: 0.5))
        .padding(.horizontal, -8)
        .frame(height: 132)
        .opacity(shown ? 1 : 0)
        .scaleEffect(shown ? 1 : 0.97)
        .onAppear { withAnimation(.spring(response: 0.5, dampingFraction: 0.85).delay(0.1)) { shown = true } }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Sheet parts

/// A step: its picture across the top, then the words and controls centred in the room left.
private struct StepLayout<Hero: View, Content: View>: View {
    @ViewBuilder var hero: () -> Hero
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            hero().frame(maxWidth: .infinity).padding(.top, 18).rise(0)
            Spacer(minLength: 6)
            content()
            Spacer(minLength: 8)
        }
    }
}

/// Three soft lights that drift a little with each step, under the board's dot grid.
private struct Aurora: View {
    let step: OnboardingView.Step
    @Environment(\.onbPalette) private var ui

    private var offsets: [CGSize] {
        switch step {
        case .welcome: return [.zero, .zero, .zero]
        case .accounts, .add: return [CGSize(width: 68, height: 15), CGSize(width: -30, height: -15), CGSize(width: -90, height: 8)]
        case .groups: return [CGSize(width: 135, height: -8), CGSize(width: -112, height: 22), CGSize(width: 45, height: -22)]
        }
    }

    var body: some View {
        let size: CGFloat = 330
        ZStack(alignment: .topLeading) {
            blob(Color(red: 0.478, green: 0.702, blue: 1), size, ui.blobOpacity)
                .offset(x: -95 + offsets[0].width, y: -180 + offsets[0].height)
            blob(Color(red: 0.761, green: 0.627, blue: 1), size, ui.blobOpacity)
                .offset(x: OnboardingView.size.width - size + 110 + offsets[1].width, y: -195 + offsets[1].height)
            blob(Color(red: 0.561, green: 0.890, blue: 0.827), size, ui.blobOpacity * (ui.dark ? 0.53 : 0.72))
                .offset(x: 145 + offsets[2].width, y: -135 + offsets[2].height)
            DotGrid(color: ui.dots)
        }
        .frame(width: OnboardingView.size.width, height: OnboardingView.size.height * 0.62, alignment: .topLeading)
        .mask(LinearGradient(stops: [.init(color: .black, location: 0.25), .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
        .animation(.timingCurve(0.22, 1, 0.36, 1, duration: 1.4), value: step)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func blob(_ color: Color, _ size: CGFloat, _ opacity: Double) -> some View {
        Circle()
            .fill(RadialGradient(colors: [color, color.opacity(0)], center: .center, startRadius: 0, endRadius: size / 2))
            .frame(width: size, height: size)
            .opacity(opacity)
    }
}

private struct DotGrid: View {
    let color: Color

    var body: some View {
        Canvas { context, size in
            var y: CGFloat = 7
            while y < size.height {
                var x: CGFloat = 7
                while x < size.width {
                    context.fill(Path(ellipseIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)), with: .color(color))
                    x += 14
                }
                y += 14
            }
        }
    }
}

struct OnbCard<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @Environment(\.onbPalette) private var ui

    var body: some View {
        content()
            .frame(maxWidth: 400)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(ui.glass)
                .shadow(color: .black.opacity(0.04), radius: 1, y: 1)
                .shadow(color: .black.opacity(0.06), radius: 14, y: 10))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(ui.edge, lineWidth: 0.5))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct OnbRow<Content: View>: View {
    var divider = false
    var minHeight: CGFloat = 52
    var inset: CGFloat = 56
    @ViewBuilder var content: () -> Content
    @Environment(\.onbPalette) private var ui

    var body: some View {
        content()
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
            .overlay(alignment: .top) {
                if divider { Rectangle().fill(ui.separator).frame(height: 0.5).padding(.leading, inset).padding(.trailing, 14) }
            }
    }
}

private struct OnbField<Content: View>: View {
    let label: String
    var divider = false
    var focused = false
    @ViewBuilder var content: () -> Content
    @Environment(\.onbPalette) private var ui

    init(_ label: String, divider: Bool = false, focused: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.label = label
        self.divider = divider
        self.focused = focused
        self.content = content
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(label).font(.system(size: 13)).foregroundStyle(ui.text2).frame(width: 52, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(ui.hover).opacity(focused ? 1 : 0).padding(.horizontal, 6).padding(.vertical, 5))
        .animation(.easeOut(duration: 0.15), value: focused)
        .overlay(alignment: .top) {
            if divider { Rectangle().fill(ui.separator).frame(height: 0.5).padding(.horizontal, 14) }
        }
    }
}

struct OnbBadge: View {
    let text: String
    @Environment(\.onbPalette) private var ui

    var body: some View {
        Text(text).font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 9).frame(height: 22)
            .foregroundStyle(ui.ok)
            .background(Capsule().fill(ui.okBg))
            .fixedSize()
    }
}

/// The service as its own app draws it: the mark in white on its color, in a squircle.
struct BrandTile: View {
    let provider: Provider
    var size: CGFloat = 30
    var muted = false

    var body: some View {
        let tint = Color(nsColor: ProviderIcon.tint(provider))
        RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
            .fill(LinearGradient(colors: [tint.opacity(0.82), tint], startPoint: .top, endPoint: .bottom))
            .overlay(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous).strokeBorder(Color.black.opacity(0.06), lineWidth: 0.5))
            .overlay(Image(nsImage: ProviderIcon.image(provider)).renderingMode(.template).resizable().scaledToFit()
                .foregroundStyle(Color.white).padding(size * 0.22))
            .frame(width: size, height: size)
            .saturation(muted ? 0 : 1)
            .opacity(muted ? 0.5 : 1)
            .accessibilityHidden(true)
    }
}

struct AppIconView: View {
    var size: CGFloat

    var body: some View {
        Image(nsImage: NSApp.applicationIconImage ?? NSImage())
            .resizable().interpolation(.high)
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
            .accessibilityHidden(true)
    }
}

private struct OnbDots: View {
    let count: Int
    let index: Int
    var select: (Int) -> Void
    @Environment(\.onbPalette) private var ui

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { page in
                Button { select(page) } label: {
                    Capsule().fill(page == index ? ui.accent : ui.edgeStrong)
                        .frame(width: page == index ? 18 : 6, height: 6)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Step \(page + 1) of \(count)")
            }
        }
        .animation(.spring(response: 0.42, dampingFraction: 0.78), value: index)
    }
}

/// "14% | 23%" drawn as the menu bar draws it: the values apart, a faint hairline between them.
struct UsageValues: View {
    let text: String
    var size: CGFloat = 12

    var body: some View {
        HStack(spacing: 5) {
            ForEach(Array(text.components(separatedBy: " | ").enumerated()), id: \.offset) { index, value in
                if index > 0 {
                    Capsule().frame(width: 1, height: size * 0.8).opacity(0.3)
                }
                Text(value).font(.system(size: size, weight: .semibold)).monospacedDigit()
            }
        }
    }
}

struct OnbSpinner: View {
    var size: CGFloat = 12
    @State private var turning = false

    var body: some View {
        Circle().trim(from: 0, to: 0.75)
            .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(turning ? 360 : 0))
            .animation(.linear(duration: 0.7).repeatForever(autoreverses: false), value: turning)
            .onAppear { turning = true }
    }
}

private struct OnbLabel: View {
    let text: String
    let arrow: Bool
    init(_ text: String, arrow: Bool) { self.text = text; self.arrow = arrow }

    var body: some View {
        HStack(spacing: 7) {
            Text(text)
            if arrow { Image(systemName: "arrow.right").font(.system(size: 12, weight: .semibold)) }
        }
    }
}

// MARK: - Styles

struct OnbPrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.onbPalette) private var ui

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13.5, weight: .semibold)).tracking(-0.1)
            .foregroundStyle(Color.white)
            .padding(.horizontal, 17).frame(height: 36)
            .background(Capsule().fill(ui.accent)
                .shadow(color: .black.opacity(0.1), radius: 1, y: 1)
                .shadow(color: ui.accent.opacity(0.28), radius: 8, y: 6))
            .brightness(configuration.isPressed ? -0.04 : 0)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(enabled ? 1 : 0.45)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
            .fixedSize()
    }
}

private struct OnbRoundButton: ButtonStyle {
    @Environment(\.onbPalette) private var ui

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: 36, height: 36)
            .background(Circle().fill(ui.control).shadow(color: .black.opacity(0.08), radius: 1.5, y: 1))
            .overlay(Circle().strokeBorder(ui.edge, lineWidth: 0.5))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

private struct OnbCloseButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverLabel(pressed: configuration.isPressed) { hovering, ui in
            configuration.label
                .foregroundStyle(hovering ? ui.text : ui.text2)
                .background(Circle().fill(ui.hover).opacity(hovering || configuration.isPressed ? 1 : 0))
        }
    }
}

struct OnbTextButton: ButtonStyle {
    var small = false

    func makeBody(configuration: Configuration) -> some View {
        HoverLabel(pressed: configuration.isPressed) { hovering, ui in
            configuration.label
                .font(.system(size: small ? 12 : 13.5))
                .labelStyle(SmallIconLabel())
                .foregroundStyle(hovering || configuration.isPressed ? ui.text : ui.text2)
                .padding(.horizontal, 6).frame(height: small ? 24 : 32)
                .contentShape(Rectangle())
        }
    }
}

struct OnbChipButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverLabel(pressed: configuration.isPressed) { hovering, ui in
            configuration.label
                .font(.system(size: 12.5, weight: .semibold))
                .padding(.horizontal, 12).frame(height: 26)
                .background(Capsule().fill(hovering || configuration.isPressed ? ui.pressed : ui.field))
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .fixedSize()
        }
    }
}

/// Button styles can't hold state; this view tracks the pointer for them.
private struct HoverLabel<Content: View>: View {
    let pressed: Bool
    @ViewBuilder var content: (_ hovering: Bool, _ ui: OnbPalette) -> Content
    @State private var hovering = false
    @Environment(\.onbPalette) private var ui

    var body: some View {
        content(hovering, ui)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.15), value: hovering)
            .animation(.easeOut(duration: 0.15), value: pressed)
    }
}

private struct SmallIconLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.font(.system(size: 10, weight: .semibold))
            configuration.title
        }
    }
}

struct OnbSwitch: ToggleStyle {
    var small = false
    @Environment(\.onbPalette) private var ui

    func makeBody(configuration: Configuration) -> some View {
        let width: CGFloat = small ? 26 : 30, height: CGFloat = small ? 16 : 18
        return Button { configuration.isOn.toggle() } label: {
            Capsule()
                .fill(configuration.isOn ? ui.accent : ui.edgeStrong)
                .frame(width: width, height: height)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(Color.white).shadow(color: .black.opacity(0.3), radius: 0.75, y: 0.5)
                        .padding(2)
                }
                .animation(.spring(response: 0.26, dampingFraction: 0.8), value: configuration.isOn)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

// MARK: - Palette and motion

/// Canvas Review's system colors (chrome/system.css), light and dark.
struct OnbPalette {
    let dark: Bool
    init(_ scheme: ColorScheme) { dark = scheme == .dark }

    private func c(_ hex: UInt32, _ alpha: Double = 1) -> Color {
        Color(.sRGB, red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255, opacity: alpha)
    }

    var panel: Color { dark ? c(0x2a2a2d) : c(0xffffff) }
    var text: Color { dark ? c(0xececee) : c(0x1d1d1f) }
    var text2: Color { dark ? c(0xa1a1a8) : c(0x6e6e73) }
    var separator: Color { dark ? c(0xffffff, 0.1) : c(0x000000, 0.1) }
    var hover: Color { dark ? c(0xffffff, 0.06) : c(0x000000, 0.045) }
    var pressed: Color { dark ? c(0xffffff, 0.1) : c(0x000000, 0.08) }
    var edge: Color { dark ? c(0xffffff, 0.1) : c(0x000000, 0.13) }
    var edgeStrong: Color { dark ? c(0xffffff, 0.22) : c(0x000000, 0.24) }
    var control: Color { dark ? c(0x313134) : c(0xffffff) }
    var field: Color { dark ? c(0xffffff, 0.07) : c(0x000000, 0.05) }
    var accent: Color { dark ? c(0x2a72e0) : c(0x0a66d8) }
    var glass: Color { dark ? c(0x303034, 0.66) : c(0xffffff, 0.74) }
    var ok: Color { dark ? c(0x4cd471) : c(0x1f8a4c) }
    var okBg: Color { dark ? c(0x4cd471, 0.14) : c(0x34c759, 0.13) }
    var warn: Color { dark ? c(0xffb340) : c(0xa35800) }
    var warnBg: Color { dark ? c(0xffb340, 0.14) : c(0xff9f0a, 0.16) }
    var dots: Color { dark ? c(0xffffff, 0.07) : c(0x000000, 0.07) }
    var blobOpacity: Double { dark ? 0.34 : 0.5 }
}

private struct OnbPaletteKey: EnvironmentKey {
    static let defaultValue = OnbPalette(.light)
}

extension EnvironmentValues {
    var onbPalette: OnbPalette {
        get { self[OnbPaletteKey.self] }
        set { self[OnbPaletteKey.self] = newValue }
    }
}

/// Each block of an arriving step rises after the one above it.
private struct Rise: ViewModifier {
    let index: Int
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 8)
            .onAppear {
                withAnimation(.spring(response: 0.56, dampingFraction: 0.9).delay(Double(index) * 0.055 + 0.08)) { shown = true }
            }
    }
}

private extension View {
    func rise(_ index: Int) -> some View { modifier(Rise(index: index)) }
}

// MARK: - Groups

/// Account chips in a group; each one can move to another group.
struct FlowChips: View {
    let items: [AccountSetup.Item]
    let groups: [AccountSetup.Group]
    let current: String
    let move: (_ id: String, _ group: String) -> Void

    var body: some View {
        if items.isEmpty {
            Text("No accounts yet. Move one here from another group.").font(.system(size: 11)).foregroundStyle(.tertiary)
        } else {
            WrapLayout(spacing: 12) {
                ForEach(items) { item in
                    Menu {
                        Section("Move to") {
                            ForEach(groups.filter { $0.id != current }) { group in
                                Button(group.name) { move(item.id, group.id) }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(nsImage: ProviderIcon.panelImage(item.provider, size: 11)).renderingMode(.original)
                            Text("\(item.providerName) · \(item.label)").font(.system(size: 12))
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .opacity(0.8)
                    .help("Move to another group")
                }
            }
        }
    }
}

/// Lays children out left to right, wrapping to new lines.
struct WrapLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 400
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += line + spacing; line = 0 }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            line = max(line, size.height)
        }
        return CGSize(width: min(widest, width), height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += line + spacing; line = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

// MARK: - Window

/// Hosts the onboarding in a window that the menu bar app can bring forward. The sheet draws its
/// own close button, as in Canvas Review, so the title bar shows nothing.
final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    private var onClose: (() -> Void)?

    convenience init(setup: AccountSetup, preview: [String: String], start: OnboardingView.Step = .welcome,
                     finish: @escaping (_ applied: Bool) -> Void) {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: OnboardingView.size),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
        window.isMovableByWindowBackground = true
        window.title = "Welcome to Usage Bar"
        window.isReleasedWhenClosed = false
        self.init(window: window)
        window.delegate = self
        var closing = false
        let view = OnboardingView(setup: setup, preview: preview, finish: { [weak self] applied in
            closing = true
            finish(applied)
            self?.close()
        }, step: start)
        window.contentView = NSHostingView(rootView: view)
        window.center()
        onClose = { if !closing { finish(false) } }
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
        onClose = nil
    }
}
