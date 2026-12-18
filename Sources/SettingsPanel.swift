import AppKit
import SwiftUI

/// Settings in place of the usage panel: groups, account labels, sign-in, switching, general.
struct SettingsPanel: View {
    @ObservedObject var setup: AccountSetup
    var done: (_ save: Bool) -> Void
    var checkForUpdates: () -> Void = {}
    var setUpAgain: (_ fresh: Bool) -> Void = { _ in }
    var layoutChanged: () -> Void = {}
    @State private var adding = false
    @State private var hovered: AnyHashable?
    @State private var switching: [Provider: Bool] = Dictionary(uniqueKeysWithValues:
        TerminalAccounts.switchable.map { ($0, TerminalAccounts.isEnabled($0)) })
    @State private var active: [Provider: String] = Dictionary(uniqueKeysWithValues:
        TerminalAccounts.switchable.map { ($0, TerminalAccounts.activeHome($0)) })

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Settings").font(.system(size: 15, weight: .medium))
                Spacer()
                Button("Cancel") { done(false) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).font(.system(size: 12))
                    .keyboardShortcut(.cancelAction)
                Button("Done") { done(true) }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.bottom, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(setup.groups) { group in groupSection(group) }
                    suggestions
                    actions
                    switchingSection
                    general
                }
                .padding(.bottom, 2)
            }
            .scrollIndicators(.never)
            .frame(maxHeight: 680)
            .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { setup.refreshStatus(plans: plans) }
        .animation(.spring(response: 0.3, dampingFraction: 0.9), value: adding)
        .onChange(of: adding) { _ in layoutChanged() }
        .onChange(of: setup.items) { _ in layoutChanged() }
        .onChange(of: setup.groups) { _ in layoutChanged() }
    }

    var plans: [String: String] = [:]

    // MARK: - Groups

    private func groupSection(_ group: AccountSetup.Group) -> some View {
        let accounts = setup.items(in: group)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let index = setup.groups.firstIndex(where: { $0.id == group.id }) {
                    InlineNameField(placeholder: "Group name", text: $setup.groups[index].name, size: 12.5, weight: .medium)
                }
                Spacer()
                Menu {
                    Button("Delete group", role: .destructive) { setup.deleteGroup(group.id) }
                        .disabled(setup.groups.count < 2)
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 16, height: 16)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .opacity(hovered == AnyHashable(group.id) ? 1 : 0)
                .accessibilityLabel("\(group.name) options")
            }
            .padding(.trailing, 10)
            .contentShape(Rectangle())
            .onHover { hovered = $0 ? AnyHashable(group.id) : (hovered == AnyHashable(group.id) ? nil : hovered) }
            VStack(spacing: 0) {
                if accounts.isEmpty {
                    Text("Empty. Move an account here, or it is removed when you save.")
                        .font(.system(size: 11)).foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10).padding(.vertical, 9)
                }
                ForEach(Array(accounts.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { Divider().padding(.leading, 44) }
                    accountRow(item, group: group)
                }
            }
            .settingsCard()
        }
        .padding(.bottom, 14)
    }

    private func accountRow(_ item: AccountSetup.Item, group: AccountSetup.Group) -> some View {
        let session = setup.signingIn[item.id]
        return HStack(spacing: 10) {
            ProviderTile(provider: item.provider, size: 24, muted: item.signedIn == false)
            VStack(alignment: .leading, spacing: 2) {
                if let index = setup.binding(item.id) {
                    InlineNameField(placeholder: "Label", text: $setup.items[index].label, size: 12.5)
                }
                HStack(spacing: 5) {
                    Text(item.providerName + ((item.email ?? item.plan).map { " · \($0)" } ?? ""))
                        .font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                        .truncationMode(.middle).layoutPriority(1)
                    if session == nil, item.signedIn == false {
                        Text("· Signed out").font(.system(size: 10.5)).foregroundStyle(.orange).fixedSize()
                    }
                }
                .help([item.email, item.plan, item.folder].compactMap { $0 }.joined(separator: " · "))
            }
            Spacer(minLength: 6)
            if let session {
                SessionStatus(session: session, compact: true)
            } else if item.signedIn == false {
                Button("Sign in") { setup.signIn(item.id) }.controlSize(.small).help(signInHelp(item.provider))
            }
            Menu {
                if setup.groups.count > 1 {
                    Section("Move to") {
                        ForEach(setup.groups.filter { $0.id != group.id }) { target in
                            Button(target.name) { setup.move(item.id, to: target.id) }
                        }
                    }
                }
                if TerminalAccounts.switchable.contains(item.provider), switching[item.provider] == true {
                    Button("Use for new terminal sessions") { activate(item.provider, home: item.home) }
                        .disabled(active[item.provider] == item.home)
                }
                Button(item.signedIn == true ? "Sign in again…" : "Sign in…") { setup.signIn(item.id) }
                Button("Show folder in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.home)]) }
                Divider()
                Button("Remove from Usage Bar", role: .destructive) { setup.remove(item.id) }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 16, height: 16)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .opacity(hovered == AnyHashable(item.id) ? 1 : 0)
            .accessibilityLabel("\(item.label) options")
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .contentShape(Rectangle())
        .onHover { hovered = $0 ? AnyHashable(item.id) : (hovered == AnyHashable(item.id) ? nil : hovered) }
    }

    @ViewBuilder
    private var suggestions: some View {
        let found = setup.suggestions
        if !found.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                sectionTitle("Found on this Mac")
                ForEach(found) { item in
                    HStack(spacing: 10) {
                        ProviderTile(provider: item.provider, size: 24, muted: true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.providerName).font(.system(size: 12))
                            Text(item.folder).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button("Add") { setup.move(item.id, to: setup.menuBarGroup) }.controlSize(.small)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.14), style: StrokeStyle(lineWidth: 0.75, dash: [3, 3])))
                }
            }
            .padding(.bottom, 12)
        }
    }

    @ViewBuilder
    private var actions: some View {
        if adding {
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("Add an account")
                AddAccountForm(setup: setup, compact: true) { _ in adding = false }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.03)))
            }
            .padding(.bottom, 16)
            .transition(.opacity.combined(with: .move(edge: .top)))
        } else {
            HStack(spacing: 16) {
                Button { adding = true } label: { Label("Add account", systemImage: "plus") }
                Button { _ = setup.addGroup() } label: { Label("New group", systemImage: "folder.badge.plus") }
                Spacer()
            }
            .buttonStyle(.plain).foregroundStyle(.secondary).font(.system(size: 12))
            .labelStyle(QuietLabelStyle())
            .padding(.top, 2).padding(.bottom, 20)
        }
    }

    // MARK: - Switching

    private var switchingSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Account switching")
            VStack(spacing: 0) {
                ForEach(Array(TerminalAccounts.switchable.enumerated()), id: \.element) { index, provider in
                    if index > 0 { Divider() }
                    switchRow(provider)
                }
            }
            .settingsCard()
        }
        .padding(.bottom, 16)
    }

    private func switchRow(_ provider: Provider) -> some View {
        let accounts = setup.items.filter { $0.enabled && $0.provider == provider }
        let on = switching[provider] == true
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.title).font(.system(size: 12.5))
                    Text("New terminal sessions use the account you pick.")
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Switch \(provider.title) accounts", isOn: Binding(get: { on }, set: { setSwitching(provider, $0) }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                    .disabled(accounts.count < 2 && !on)
                    .help(accounts.count < 2 && !on ? "Add a second \(provider == .claude ? "Claude" : provider.title) account first" : "")
            }
            if on {
                Picker("Use", selection: Binding(get: { active[provider] ?? "" }, set: { activate(provider, home: $0) })) {
                    ForEach(accounts) { item in Text(item.label).tag(item.home) }
                }
                .pickerStyle(.menu).controlSize(.small).font(.system(size: 11)).fixedSize()
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
    }

    private func setSwitching(_ provider: Provider, _ enabled: Bool) {
        if enabled, !TerminalAccounts.hookInstalled() {
            let alert = NSAlert()
            alert.messageText = "Add Usage Bar to your shell?"
            alert.informativeText = "To switch \(provider.title) accounts in new terminal sessions, Usage Bar adds one line to \(TerminalAccounts.shellFiles().map { "~/" + $0.lastPathComponent }.joined(separator: ", ")) that reads ~/.usage-bar/shell-env. Your sign-ins aren't touched."
            alert.addButton(withTitle: "Add Line")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            do { try TerminalAccounts.installHook() } catch {
                let failure = NSAlert(error: error)
                failure.runModal()
                return
            }
        }
        if enabled, active[provider].map({ home in !setup.items.contains { $0.home == home } }) ?? true,
           let first = setup.items.first(where: { $0.enabled && $0.provider == provider }) {
            activate(provider, home: first.home)
        }
        TerminalAccounts.setEnabled(provider, enabled)
        switching[provider] = enabled
        layoutChanged()
    }

    private func activate(_ provider: Provider, home: String) {
        TerminalAccounts.setActive(provider, home: home)
        active[provider] = WorkspaceStore.expand(home)
    }

    // MARK: - General

    private var general: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Display")
            VStack(spacing: 0) {
                optionRow("Show usage as") {
                    Picker("Show usage as", selection: $setup.display.showsRemaining) {
                        Text("Used").tag(false)
                        Text("Left").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
                }
                Divider().padding(.leading, 10)
                optionToggle("5-hour limit in the menu bar", isOn: $setup.display.showsSession)
                Divider().padding(.leading, 10)
                optionToggle("5-hour limit in this panel", isOn: $setup.display.panelShowsSession)
                Divider().padding(.leading, 10)
                optionToggle("Other limits in this panel", isOn: $setup.display.panelShowsOtherLimits)
                Divider().padding(.leading, 10)
                optionToggle("Activity stats", isOn: $setup.display.panelShowsActivity)
            }
            .settingsCard()
            .padding(.bottom, 10)
            sectionTitle("App")
            VStack(spacing: 0) {
                optionToggle("Open at login", isOn: $setup.openAtLogin)
            }
            .settingsCard()
            HStack(spacing: 14) {
                Button("Check for updates…", action: checkForUpdates)
                // Option-click starts over as on first launch; handy for testing the onboarding.
                Button("Set up again…") { setUpAgain(NSEvent.modifierFlags.contains(.option)) }
            }
            .buttonStyle(.plain).foregroundStyle(.secondary).font(.system(size: 11.5))
            .padding(.top, 8).padding(.leading, 2)
        }
    }

    private func optionRow<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        HStack {
            Text(title).font(.system(size: 12.5))
            Spacer(minLength: 8)
            control()
        }
        .frame(minHeight: 22)
        .padding(.horizontal, 10).padding(.vertical, 6)
    }

    private func optionToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        optionRow(title) {
            Toggle(title, isOn: isOn).toggleStyle(.switch).controlSize(.mini).labelsHidden()
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
    }
}

/// A quiet inset surface for a list of rows: no outline, just a hint of fill.
extension View {
    func settingsCard() -> some View {
        background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
    }
}

/// Icon and title close together, the icon a touch smaller.
struct QuietLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.system(size: 11))
            configuration.title
        }
        .contentShape(Rectangle())
    }
}
