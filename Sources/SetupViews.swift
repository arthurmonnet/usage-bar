import AppKit
import SwiftUI

/// Building blocks shared by onboarding and the settings view in the panel.

struct ProviderTile: View {
    let provider: Provider
    var size: CGFloat = 28
    var muted = false

    var body: some View {
        BrandTile(provider: provider, size: size, muted: muted)
    }
}

/// The provider's own mark on a plain white tile, the way an app icon sits in a list.
struct BrandTile: View {
    let provider: Provider
    var size: CGFloat = 30
    var muted = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
        shape.fill(Color.white)
            .overlay(shape.strokeBorder(Color.black.opacity(0.1), lineWidth: 0.5))
            .overlay { logo.padding(size * (provider == .codex ? 0.16 : 0.2)) }
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.06), radius: 1, y: 0.5)
            .saturation(muted ? 0 : 1)
            .opacity(muted ? 0.5 : 1)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var logo: some View {
        if let image = ProviderIcon.brand(provider) {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
        } else {
            Image(nsImage: ProviderIcon.panelImage(provider)).resizable().scaledToFit()
        }
    }
}

/// The provider's own mark without a tile, for inline use.
struct BrandMark: View {
    let provider: Provider
    var size: CGFloat = 12

    var body: some View {
        Group {
            if let image = ProviderIcon.brand(provider) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
            } else {
                Image(nsImage: ProviderIcon.panelImage(provider)).resizable().scaledToFit()
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A text field that reads as a name until you edit it: no box, no underline until hovered.
struct InlineNameField: View {
    let placeholder: String
    @Binding var text: String
    var size: CGFloat = 13
    var weight: Font.Weight = .medium
    @FocusState private var focused: Bool
    @State private var hovering = false

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: size, weight: weight))
            .focused($focused)
            .fixedSize()
            .padding(.bottom, 1)
            .overlay(alignment: .bottom) {
                // Nothing at rest: the name reads as a name. Pointing at it or editing shows the line.
                DashedLine()
                    .stroke(focused ? Color.accentColor : Color.secondary.opacity(hovering ? 0.45 : 0), lineWidth: 1)
                    .frame(height: 1)
            }
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.15), value: focused)
            .animation(.easeOut(duration: 0.15), value: hovering)
            .help("Rename")
    }
}

struct DashedLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

func signInHelp(_ provider: Provider) -> String {
    switch provider {
    case .claude: return "Opens Claude sign-in in your browser"
    case .codex: return "Opens ChatGPT sign-in in your browser"
    default: return "Opens Google sign-in in your browser"
    }
}

struct SessionStatus: View {
    @ObservedObject var session: SignInSession
    var compact = false

    var body: some View {
        switch session.phase {
        case .waiting:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small).scaleEffect(compact ? 0.7 : 0.8).frame(width: 14, height: 14)
                Text(compact ? "Waiting…" : "Waiting for you to sign in in your browser")
                    .font(.system(size: compact ? 11 : 12)).foregroundStyle(.secondary)
                if !compact { Spacer(minLength: 8) }
                Button("Open again") { session.openAgain() }
                    .buttonStyle(.link).font(.system(size: compact ? 11 : 12))
            }
        case .failed(let message):
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                Text(message).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(compact ? 1 : 2)
                Button("Retry") { session.start() }.buttonStyle(.link).font(.system(size: 11))
            }.help(message)
        case .signedIn:
            Text("Signed in").font(.system(size: compact ? 11 : 12)).foregroundStyle(.green)
        case .idle:
            EmptyView()
        }
    }
}

/// Provider choice, label and sign-in for a new account.
struct AddAccountForm: View {
    @ObservedObject var setup: AccountSetup
    var compact = false
    /// Pins the buttons to the bottom, level with the onboarding footer.
    var fillHeight = false
    var onDone: (_ added: Bool) -> Void
    @State private var provider: Provider = .claude
    @State private var label = ""
    @State private var session: SignInSession?
    @State private var home = ""
    @FocusState private var labelFocused: Bool

    private var antigravityTaken: Bool { setup.hasAntigravity }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 14) {
            HStack(spacing: compact ? 6 : 10) {
                ForEach(WorkspaceStore.setupProviders, id: \.self) { option in
                    providerCard(option)
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("Label").font(.system(size: compact ? 11 : 12)).foregroundStyle(.secondary)
                TextField(provider == .antigravity ? "Personal" : "Side projects", text: $label)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(compact ? .regular : .large)
                    .focused($labelFocused)
                    .disabled(session != nil)
                    .onSubmit(start)
                Text(caption).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let session {
                SessionStatus(session: session)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if fillHeight { Spacer(minLength: 0) }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") {
                    session?.stop()
                    onDone(false)
                }
                .keyboardShortcut(.cancelAction)
                Button(session == nil ? "Sign in with \(provider == .claude ? "Claude" : provider == .codex ? "ChatGPT" : "Google")" : "Waiting…") {
                    start()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(session != nil || (provider == .antigravity && antigravityTaken))
            }
            .controlSize(compact ? .regular : .large)
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.9), value: session != nil)
        .onAppear { labelFocused = true }
    }

    private var caption: String {
        if provider == .antigravity {
            return antigravityTaken ? "Antigravity keeps one Google account per Mac, and it's already added."
                : "Antigravity keeps one Google account per Mac."
        }
        let folder = WorkspaceStore.tildePath(setup.newHome(provider, label: label.isEmpty ? "account" : label))
        return "Shown in the menu and panel. Profile folder: \(folder)"
    }

    private func providerCard(_ option: Provider) -> some View {
        let selected = provider == option
        return Button {
            guard session == nil else { return }
            withAnimation(.easeOut(duration: 0.15)) { provider = option }
        } label: {
            HStack(spacing: 8) {
                ProviderTile(provider: option, size: compact ? 20 : 26)
                Text(option == .claude ? "Claude" : option.title)
                    .font(.system(size: compact ? 12 : 13))
                    .lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, compact ? 8 : 10).frame(height: compact ? 34 : 46)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.025)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: selected ? 1.5 : 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func start() {
        guard session == nil, !(provider == .antigravity && antigravityTaken) else { return }
        let name = label.trimmingCharacters(in: .whitespaces)
        let folder = setup.newHome(provider, label: name.isEmpty ? "account" : name)
        home = folder
        let chosen = provider
        let new = SignInSession(provider: chosen, home: folder)
        new.onSignedIn = {
            setup.addAccount(chosen, label: name.isEmpty ? (chosen == .claude ? "Claude" : chosen.title) : name,
                             home: folder, signedIn: true)
            session = nil
            onDone(true)
        }
        session = new
        new.start()
    }
}
