import AppKit
import SwiftUI

/// First launch, in the same sheet as Canvas Review's onboarding: soft lights over a dot grid, the
/// words and one card under them, and a footer that stays put while the steps slide past each other.
struct OnboardingView: View {
    enum Step: Int, Comparable {
        case accounts, add, groups, display
        static func < (a: Step, b: Step) -> Bool { a.rawValue < b.rawValue }
        var dot: Int { self == .display ? 2 : self == .groups ? 1 : 0 }
    }

    static let size = CGSize(width: 480, height: 460)

    @ObservedObject var setup: AccountSetup
    var finish: (_ applied: Bool) -> Void
    @State var step: Step = .accounts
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
                    case .accounts: accounts
                    case .add: add
                    case .groups: groups
                    case .display: display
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
        .ignoresSafeArea()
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

    private var accounts: some View {
        let shown = setup.items
        return StepLayout {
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
                    .scrollIndicators(.never)
                    .frame(maxHeight: 218)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 20).rise(3)
            }
            Button { go(.add) } label: {
                Label("Add another account", systemImage: "plus")
            }
            .buttonStyle(OnbTextButton(small: true))
            .padding(.top, 8).rise(4)
        }
        .onAppear { setup.refreshStatus() }
    }

    private func accountRow(_ item: AccountSetup.Item) -> some View {
        let session = setup.signingIn[item.id]
        return HStack(spacing: 12) {
            BrandTile(provider: item.provider, size: 30, muted: !item.enabled)
            VStack(alignment: .leading, spacing: 1) {
                if let index = setup.binding(item.id) {
                    InlineNameField(placeholder: "Label", text: $setup.items[index].label, size: 13.5, weight: .medium)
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
        StepLayout {
            title("Add an account").rise(1)
            lede("Each account gets its own profile, so you stay signed in to all of them.").rise(2)
            AddFields(setup: setup, draft: draft).padding(.top, 20).rise(3)
            AddHint(setup: setup, draft: draft).padding(.top, 10).rise(4)
        }
    }

    private var groups: some View {
        StepLayout {
            title("Choose what the menu bar shows").rise(1)
            lede("Groups keep accounts side by side. Drag an account to reorder or move it. One group sits in the menu bar.").rise(2)
            OnbCard {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(setup.groups.enumerated()), id: \.element.id) { index, group in
                            GroupDropRow(divider: index > 0) { id in
                                withAnimation(.easeOut(duration: 0.2)) { setup.move(id, to: group.id) }
                            } content: { groupRow(group) }
                        }
                    }
                }
                .scrollIndicators(.never)
                .frame(maxHeight: 190)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 20).rise(3)
            Button { withAnimation(.easeOut(duration: 0.2)) { _ = setup.addGroup() } } label: {
                Label("New group", systemImage: "plus")
            }
            .buttonStyle(OnbTextButton(small: true))
            .padding(.top, 8).rise(4)
        }
    }

    private func groupRow(_ group: AccountSetup.Group) -> some View {
        let selected = setup.menuBarGroup == group.id
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                if let index = setup.groups.firstIndex(where: { $0.id == group.id }) {
                    InlineNameField(placeholder: "Group name", text: $setup.groups[index].name, size: 13.5, weight: .medium)
                }
                FlowChips(items: setup.items(in: group), groups: setup.groups, current: group.id) { id, target, before in
                    withAnimation(.easeOut(duration: 0.2)) { setup.move(id, to: target, before: before) }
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

    private var display: some View {
        StepLayout {
            title("How should usage read?").rise(1)
            lede("You can change these later in Settings.").rise(2)
            OnbCard {
                VStack(spacing: 0) {
                    OnbRow(divider: false, inset: 14) {
                        HStack(spacing: 12) {
                            optionText("Show usage as", detail: setup.display.showsRemaining ? "What's left before each limit" : "How much of each limit is used")
                            Spacer(minLength: 8)
                            OnbSegments(options: [(false, "Used"), (true, "Left")], selection: $setup.display.showsRemaining)
                        }
                    }
                    OnbRow(divider: true, inset: 14) {
                        HStack(spacing: 12) {
                            optionText("5-hour limit", detail: "Next to the weekly one, when a plan has it")
                            Spacer(minLength: 8)
                            Toggle("Show the 5-hour limit in the menu bar", isOn: $setup.display.showsSession)
                                .toggleStyle(OnbSwitch()).labelsHidden()
                        }
                    }
                    OnbRow(divider: true, inset: 14) {
                        HStack(spacing: 12) {
                            optionText("Open at login", detail: "Start Usage Bar when you log in")
                            Spacer(minLength: 8)
                            Toggle("Open at login", isOn: $setup.openAtLogin).toggleStyle(OnbSwitch()).labelsHidden()
                        }
                    }
                }
            }
            .padding(.top, 20).rise(3)
        }
    }

    private func optionText(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 13.5, weight: .medium))
            Text(detail).font(.system(size: 12)).foregroundStyle(ui.text2).lineLimit(1)
        }
    }

    // MARK: - Type

    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: 22, weight: .medium)).tracking(-0.4)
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
                Image(systemName: "xmark").font(.system(size: 10, weight: .medium)).frame(width: 26, height: 26)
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
                go(page == 0 ? .accounts : page == 1 ? .groups : .display)
            }
            HStack(spacing: 10) {
                if step == .accounts {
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
        case .accounts:
            Button { go(.groups) } label: { OnbLabel("Continue", arrow: true) }
                .buttonStyle(OnbPrimaryButton()).keyboardShortcut(.defaultAction)
                .disabled(!setup.items.contains(where: \.enabled))
        case .add:
            AddPrimary(setup: setup, draft: draft) { go(.accounts) }
        case .groups:
            Button { go(.display) } label: { OnbLabel("Continue", arrow: true) }
                .buttonStyle(OnbPrimaryButton()).keyboardShortcut(.defaultAction)
        case .display:
            Button { finish(true) } label: { OnbLabel("Finish", arrow: false) }
                .buttonStyle(OnbPrimaryButton()).keyboardShortcut(.defaultAction)
        }
    }

    private func back() {
        switch step {
        case .accounts: break
        case .add: draft.reset(); go(.accounts)
        case .groups: go(.accounts)
        case .display: go(.groups)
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
                BrandMark(provider: option, size: 12)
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
                    Image(systemName: "arrow.right").font(.system(size: 12, weight: .medium))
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
            } else if let email = item.email {
                Text(email).foregroundStyle(ui.text2).truncationMode(.middle).help(email)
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

// MARK: - Sheet parts

/// A step: the words and controls from the top, under the close button.
private struct StepLayout<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            content()
            Spacer(minLength: 8)
        }
        .padding(.top, 52)
    }
}

/// Three soft lights that drift a little with each step, under the board's dot grid.
private struct Aurora: View {
    let step: OnboardingView.Step
    @Environment(\.onbPalette) private var ui

    private var offsets: [CGSize] {
        switch step {
        case .accounts, .add: return [.zero, .zero, .zero]
        case .groups: return [CGSize(width: 68, height: 15), CGSize(width: -30, height: -15), CGSize(width: -90, height: 8)]
        case .display: return [CGSize(width: 135, height: -8), CGSize(width: -112, height: 22), CGSize(width: 45, height: -22)]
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
            DotGrid(color: ui.dots).opacity(0.5)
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
            .opacity(opacity * 0.6)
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

/// The service as its own app draws it: the mark in white on its color, in a squircle.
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
            if arrow { Image(systemName: "arrow.right").font(.system(size: 12, weight: .medium)) }
        }
    }
}

// MARK: - Styles

struct OnbPrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.onbPalette) private var ui

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13.5, weight: .medium)).tracking(-0.1)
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
                .font(.system(size: 12.5, weight: .medium))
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
            configuration.icon.font(.system(size: 10, weight: .medium))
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

/// Account chips in a group. Drag one onto another chip to place it there, onto another group, or move it from its menu.
struct FlowChips: View {
    let items: [AccountSetup.Item]
    let groups: [AccountSetup.Group]
    let current: String
    let move: (_ id: String, _ group: String, _ before: String?) -> Void
    @State private var target: String?
    @Environment(\.onbPalette) private var ui

    var body: some View {
        if items.isEmpty {
            Text("No accounts yet. Drag one here.").font(.system(size: 12)).foregroundStyle(.tertiary)
        } else {
            WrapLayout(spacing: 12) {
                ForEach(items) { item in
                    chip(item)
                }
            }
        }
    }

    private func chip(_ item: AccountSetup.Item) -> some View {
        HStack(spacing: 4) {
            BrandMark(provider: item.provider, size: 12)
            Text("\(item.providerName) · \(item.label)").font(.system(size: 12))
        }
        .opacity(0.8)
        .fixedSize()
        .contentShape(Rectangle())
        .overlay(alignment: .leading) {
            Capsule().fill(ui.accent).frame(width: 2, height: 14).offset(x: -7)
                .opacity(target == item.id ? 1 : 0)
        }
        .dropDestination(for: String.self) { ids, _ in
            ids.forEach { move($0, current, item.id) }
            return !ids.isEmpty
        } isTargeted: { inside in
            if inside { target = item.id } else if target == item.id { target = nil }
        }
        .animation(.easeOut(duration: 0.12), value: target)
        .onHover { inside in
            if inside { NSCursor.openHand.push() } else { NSCursor.pop() }
        }
        .draggable(item.id) {
            HStack(spacing: 4) {
                BrandMark(provider: item.provider, size: 12)
                Text("\(item.providerName) · \(item.label)").font(.system(size: 12))
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Capsule().fill(.regularMaterial))
        }
        .contextMenu {
            Section("Move to") {
                ForEach(groups.filter { $0.id != current }) { group in
                    Button(group.name) { move(item.id, group.id, nil) }
                }
            }
        }
        .help("Drag to reorder or move to another group")
        .accessibilityElement(children: .combine)
        .accessibilityActions {
            ForEach(groups.filter { $0.id != current }) { group in
                Button("Move to \(group.name)") { move(item.id, group.id, nil) }
            }
        }
    }
}

/// Two or three short choices in the sheet's own segmented look.
struct OnbSegments<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value
    @Environment(\.onbPalette) private var ui

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { value, label in
                let selected = selection == value
                Button {
                    withAnimation(.easeOut(duration: 0.18)) { selection = value }
                } label: {
                    Text(label).font(.system(size: 12.5, weight: .medium))
                        .padding(.horizontal, 12).frame(height: 24)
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
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ui.field))
    }
}

/// A group row that takes accounts dropped on it, and lights up while one hovers.
private struct GroupDropRow<Content: View>: View {
    var divider: Bool
    var drop: (_ id: String) -> Void
    @ViewBuilder var content: () -> Content
    @State private var targeted = false
    @Environment(\.onbPalette) private var ui

    var body: some View {
        OnbRow(divider: divider, minHeight: 56, inset: 14) { content() }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(ui.accent.opacity(targeted ? 0.08 : 0)).padding(2))
            .dropDestination(for: String.self) { ids, _ in
                ids.forEach(drop)
                return !ids.isEmpty
            } isTargeted: { targeted = $0 }
            .animation(.easeOut(duration: 0.12), value: targeted)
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

    convenience init(setup: AccountSetup, start: OnboardingView.Step = .accounts,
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
        let view = OnboardingView(setup: setup, finish: { [weak self] applied in
            closing = true
            finish(applied)
            self?.close()
        }, step: start)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        window.contentView = host
        // The content runs under the hidden titlebar, so the frame is the sheet size.
        window.setFrame(NSRect(origin: .zero, size: OnboardingView.size), display: false)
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
