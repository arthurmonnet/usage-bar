import AppKit
import ServiceManagement
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSPopoverDelegate {
    var statusItem: NSStatusItem!
    let menu = NSMenu()
    let popover = NSPopover()
    let panelModel = PanelModel()
    var workspaces = WorkspaceStore.workspaces()
    var onboarding: OnboardingWindowController?
    var panelController: NSHostingController<UsagePanel>?
    var panelResizeObserver: NSObjectProtocol?
    private var panelResizeScheduled = false
    private var resizingPanel = false
    var outsideClickMonitor: Any?
    var localClickMonitor: Any?
    var capturedLivePanel = false
    private let activityQueue = DispatchQueue(label: "com.usagebar.activity", qos: .utility)
    private var activityIndex: ActivityIndex?
    private var activityRefreshedAt: Date?
    var usage: [String: UsageState] = [:]
    var lastRefresh: Date?
    var refreshing = false
    var refreshPending = false
    var heartbeating = false
    var menuOpen = false
    var menuNeedsRebuild = false
    var unknownClaudeEmail: String?
    let defaults = UserDefaults.standard

    func applicationDidFinishLaunching(_ notification: Notification) {
        migratePreferences()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePanel)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        panelModel.refresh = { [weak self] in self?.refresh() }
        panelModel.settings = { [weak self] in self?.openSettings() }
        panelModel.finishSettings = { [weak self] in self?.finishSettings(save: $0) }
        panelModel.checkForUpdates = { Updater.shared.checkForUpdates() }
        panelModel.setUpAgain = { [weak self] in self?.showOnboarding(fresh: $0) }
        panelModel.signIn = { [weak self] in self?.signIn($0) }
        panelModel.quit = { NSApp.terminate(nil) }
        panelModel.selectMenuWorkspace = { [weak self] in self?.setMenuWorkspace($0) }
        panelModel.layoutChanged = { [weak self] in self?.schedulePanelResize() }
        menu.delegate = self
        if let button = statusItem.button {
            button.title = "·"
            button.imagePosition = .imageOnly
        }
        usage = UsageCache.initialStates(workspaces.flatMap(\.profiles))
        updateStatusButton()
        rebuildMenu()
        Updater.shared.start()
        refresh()
        showOnboardingIfNeeded()

        let timer = Timer(timeInterval: 300, repeats: true) { [weak self] _ in self?.refresh() }
        timer.tolerance = 30
        RunLoop.main.add(timer, forMode: .common)
        // Advance the reset arc from the existing timestamp; no quota request or log scan.
        let clock = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.updateStatusButton() }
        clock.tolerance = 5
        RunLoop.main.add(clock, forMode: .common)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self?.refresh() }
        }

        if ProcessInfo.processInfo.environment["DEBUG_SHOOT"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.debugShoot() }
        }
        if let target = ProcessInfo.processInfo.environment["DEBUG_SWITCH"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.performClaudeSwitch(to: target)
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { NSApp.terminate(nil) }
            }
        }
    }

    func migratePreferences() {
        ["autopilot", "autopilot-last-switch", "autopilot-last-reason", "pinned-account-id"].forEach {
            defaults.removeObject(forKey: $0)
        }
    }

    // MARK: - Refresh

    func refresh() {
        refreshActivity(force: true)
        // At most hourly; re-prices activity only when the list actually changed.
        CommunityPrices.shared.checkIfDue { [weak self] in self?.refreshActivity(force: true) }
        guard !refreshing else {
            refreshPending = true
            return
        }
        refreshing = true
        panelModel.refreshing = true
        let profiles = workspaces.flatMap(\.profiles)
        let group = DispatchGroup()
        let lock = NSLock()
        var result: [String: UsageState] = [:]
        for profile in profiles {
            group.enter()
            DispatchQueue.global(qos: .utility).async { [weak self] in
                defer { group.leave() }
                guard let self else { return }
                let state: UsageState = autoreleasepool {
                    let (snapshot, error) = WorkspaceUsageClient.fetch(profile)
                    if let snapshot {
                        UsageCache.save(profile.id, snapshot)
                        return .fresh(snapshot)
                    }
                    return self.fallback(profile.id, error)
                }
                lock.lock()
                result[profile.id] = state
                lock.unlock()
            }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self else { return }
            self.usage = result
            self.lastRefresh = Date()
            self.refreshing = false
            self.updateStatusButton()
            self.rebuildMenu()
            self.captureLivePanelIfRequested()
            if self.refreshPending {
                self.refreshPending = false
                self.refresh()
            }
        }
    }

    func refreshActivity(force: Bool = false) {
        // Hidden stats cost nothing: no scan, and the index is let go until they come back.
        guard UsageDisplay.load(defaults).panelShowsActivity else {
            if panelModel.activity != nil || activityRefreshedAt != nil {
                panelModel.activity = nil
                activityRefreshedAt = nil
                activityQueue.async { [weak self] in self?.activityIndex = nil }
            }
            return
        }
        guard !panelModel.activityReading else { return }
        if !force, let date = activityRefreshedAt, Date().timeIntervalSince(date) < 60 { return }
        panelModel.activityReading = true
        activityQueue.async { [weak self] in
            guard let self else { return }
            let snapshot = autoreleasepool {
                if self.activityIndex == nil { self.activityIndex = ActivityIndex() }
                return self.activityIndex!.scan()
            }
            DispatchQueue.main.async {
                self.panelModel.activity = snapshot
                self.panelModel.activityReading = false
                self.activityRefreshedAt = Date()
                self.schedulePanelResize()
                self.captureLivePanelIfRequested()
            }
        }
    }

    /// The provider's browser sign-in, watched from the panel row; usage refreshes once it lands.
    func signIn(_ profile: AccountProfile) {
        guard let home = profile.homePath else { return }
        let session = panelModel.signingIn[profile.id] ?? SignInSession(provider: profile.provider, home: home)
        session.onSignedIn = { [weak self] in
            self?.panelModel.signingIn[profile.id] = nil
            self?.refresh()
        }
        panelModel.signingIn[profile.id] = session
        session.start()
        schedulePanelResize()
    }

    // MARK: - Settings and onboarding

    func openSettings() {
        // Start from what the panel shows now, saved or detected; other folders found are offered.
        let setup = AccountSetup(config: WorkspaceStore.config(), detected: WorkspaceStore.detect(),
                                 menuBarGroup: WorkspaceStore.selected(defaults, in: workspaces))
        NSApp.activate(ignoringOtherApps: true)
        panelModel.editing = setup
        schedulePanelResize()
    }

    func finishSettings(save: Bool) {
        guard let setup = panelModel.editing else { return }
        panelModel.editing = nil
        if save {
            do {
                try setup.apply(defaults: defaults)
                reloadWorkspaces()
            } catch {
                errorAlert("Couldn't save settings", error.localizedDescription)
            }
        }
        schedulePanelResize()
    }

    /// Reads the saved layout again and re-checks every account.
    func reloadWorkspaces() {
        workspaces = WorkspaceStore.workspaces()
        let profiles = workspaces.flatMap(\.profiles)
        let initial = UsageCache.initialStates(profiles)
        usage = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, usage[$0.id] ?? initial[$0.id]) }
            .compactMap { id, state in state.map { (id, $0) } })
        activityQueue.async { [weak self] in
            self?.activityIndex = nil
            DispatchQueue.main.async { self?.refreshActivity(force: true) }
        }
        updateStatusButton()
        rebuildMenu()
        refresh()
    }

    private static let onboardingKey = "did-show-onboarding"

    /// First launch on a Mac without a saved layout.
    func showOnboardingIfNeeded() {
        guard WorkspaceStore.load() == nil, !defaults.bool(forKey: Self.onboardingKey),
              ProcessInfo.processInfo.environment["DEBUG_SHOOT"] != "1",
              !CommandLine.arguments.contains("--capture-live") else { return }
        showOnboarding(fresh: true)
    }

    /// Fresh: from what's on this Mac; otherwise from the saved layout.
    func showOnboarding(fresh: Bool) {
        popover.performClose(nil)
        if let onboarding { onboarding.show(); return }
        defaults.set(true, forKey: Self.onboardingKey)
        let setup = AccountSetup(config: fresh ? nil : WorkspaceStore.load(),
                                 detected: WorkspaceStore.detect(),
                                 menuBarGroup: WorkspaceStore.selected(defaults, in: workspaces))
        let controller = OnboardingWindowController(setup: setup) { [weak self] applied in
            guard let self else { return }
            if applied {
                do { try setup.apply(defaults: self.defaults) } catch {
                    self.errorAlert("Couldn't save your accounts", error.localizedDescription)
                }
                self.reloadWorkspaces()
            }
            DispatchQueue.main.async { self.onboarding = nil }
        }
        onboarding = controller
        controller.show()
    }

    func fallback(_ id: String, _ reason: String) -> UsageState {
        if reason == WorkspaceUsageClient.claudeSignInRequired || reason == WorkspaceUsageClient.antigravitySignInRequired {
            UsageCache.remove(id)
            return .unavailable(reason)
        }
        if let cached = UsageCache.load(id) { return .stale(cached, reason) }
        return .unavailable(reason)
    }

    func heartbeatClaudeIfNeeded(_ names: [String]) {
        guard !heartbeating else { return }
        let due = names.filter { name in
            guard let last = defaults.object(forKey: "heartbeat-\(name)") as? Date else { return true }
            return Date().timeIntervalSince(last) >= 1_200
        }
        guard !due.isEmpty else { return }
        heartbeating = true
        due.forEach { defaults.set(Date(), forKey: "heartbeat-\($0)") }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            for name in due { _ = AccountStore.run(AccountStore.claudeCLI, ["refresh", name]) }
            DispatchQueue.main.async {
                self?.heartbeating = false
                self?.refresh()
            }
        }
    }

    func reconcileClaudeEmail(_ liveEmail: String?, active: String?) {
        guard let liveEmail, let active else { return }
        let known = AccountStore.claudeAccounts().compactMap { defaults.string(forKey: "email-\($0)") }
        let activeEmail = defaults.string(forKey: "email-\(active)")
        if activeEmail == nil || activeEmail == liveEmail {
            defaults.set(liveEmail, forKey: "email-\(active)")
            unknownClaudeEmail = nil
        } else if known.contains(liveEmail) {
            unknownClaudeEmail = nil
        } else {
            unknownClaudeEmail = liveEmail
        }
    }

    // MARK: - Status bar

    func displayedProfiles() -> [AccountProfile] {
        workspaces.first { $0.id == WorkspaceStore.selected(defaults, in: workspaces) }?.profiles ?? []
    }

    func updateStatusButton() {
        guard let button = statusItem.button else { return }
        let profiles = displayedProfiles()
        let claude = profiles.first { $0.provider == .claude }.flatMap { usage[$0.id] }
        let codex = profiles.first { $0.provider == .codex }.flatMap { usage[$0.id] }
        let antigravity = profiles.first { $0.provider == .antigravity }
            ?? workspaces.lazy.flatMap(\.profiles).first { $0.provider == .antigravity }
        var entries: [(provider: Provider, state: UsageState?)] = [(.claude, claude), (.codex, codex)]
        if let antigravity {
            entries.append((.antigravity, usage[antigravity.id]))
        }
        button.title = ""
        button.imagePosition = .imageOnly
        button.image = Render.statusSummary(entries, display: UsageDisplay.load(defaults))
        button.setAccessibilityLabel("Claude and Codex usage" + (antigravity == nil ? "" : ", and Antigravity Gemini usage"))
        var tooltipProfiles = profiles.filter { $0.provider == .claude || $0.provider == .codex }
        if let antigravity { tooltipProfiles.append(antigravity) }
        let display = UsageDisplay.load(defaults)
        button.toolTip = tooltipProfiles.map { profile in
            let state = usage[profile.id]
            let name = profile.provider == .claude ? "Claude" : profile.provider.title
            let cached = state?.isStale == true ? " (cached)" : ""
            let session = UsagePresentation.sessionWindow(state?.usage, provider: profile.provider)
            let weekly = UsagePresentation.weeklyWindow(state?.usage, provider: profile.provider)
            var parts = ["\(name) · \(profile.name)"]
            if let session {
                parts.append("5h: \(display.text(session)) \(display.word)")
                parts.append(UsagePresentation.reset(session))
            }
            if let weekly { parts.append("week: \(display.text(weekly)) \(display.word)") }
            if session == nil, weekly == nil { parts.append("Unavailable") }
            return parts.joined(separator: " · ") + cached
        }.joined(separator: "\n")
        button.setAccessibilityValue(button.toolTip)
        panelModel.workspaces = workspaces
        panelModel.menuWorkspaceID = WorkspaceStore.selected(defaults, in: workspaces)
        let current = UsageDisplay.load(defaults)
        let activityToggled = current.panelShowsActivity != panelModel.display.panelShowsActivity
        panelModel.display = current
        if activityToggled { refreshActivity(force: true) }
        panelModel.entries = workspaces.flatMap(\.profiles).map { PanelEntry(profile: $0, state: usage[$0.id]) }
        panelModel.refreshing = refreshing
        panelModel.lastRefresh = lastRefresh
        schedulePanelResize()
    }

    @objc func togglePanel() {
        refreshActivity()
        guard let button = statusItem.button else { return }
        if NSApp.currentEvent?.type == .rightMouseUp { showSettings(); return }
        if popover.isShown { popover.performClose(nil); return }
        // Measure the populated view before AppKit chooses the popover's placement.
        // A controller created at launch measures the empty model and grows upward later.
        let controller = NSHostingController(rootView: UsagePanel(model: panelModel))
        controller.sizingOptions = []
        controller.view.appearance = NSAppearance(named: .darkAqua)
        popover.appearance = NSAppearance(named: .darkAqua)
        panelController = controller
        popover.contentViewController = controller
        sizePanel()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        anchorPanel()
        if lastRefresh == nil || Date().timeIntervalSince(lastRefresh!) >= 30 { refresh() }
    }

    private func schedulePanelResize() {
        guard popover.isShown, !panelResizeScheduled else { return }
        panelResizeScheduled = true
        // Measure after SwiftUI has received all changes from this event.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.panelResizeScheduled = false
            if self.popover.isShown { self.sizePanel() }
        }
    }

    private func sizePanel() {
        guard let controller = panelController else { return }
        let ideal = controller.sizeThatFits(in: NSSize(width: 360, height: PanelTopLayout.measuringHeight))
        let size = NSSize(width: 360, height: ceil(ideal.height))
        if !popover.isShown {
            controller.view.setFrameSize(size)
            popover.contentSize = size
            return
        }
        guard popover.contentSize != size else { return }
        // NSPopover owns the hosted view's frame once shown. Resize only the
        // popover and keep its top edge anchored within the same layout pass.
        resizingPanel = true
        defer { resizingPanel = false }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            popover.contentSize = size
            anchorPanel()
            controller.view.layoutSubtreeIfNeeded()
        }
    }

    func anchorPanel() {
        guard popover.isShown, let window = panelController?.view.window,
              let button = statusItem.button, let statusWindow = button.window,
              let screen = statusWindow.screen else { return }
        let anchor = statusWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let frame = PanelPlacement.belowMenuBar(window.frame, anchor: anchor, visible: screen.visibleFrame)
        if window.frame.origin != frame.origin { window.setFrameOrigin(frame.origin) }
    }

    func popoverDidShow(_ notification: Notification) {
        if let observer = panelResizeObserver { NotificationCenter.default.removeObserver(observer) }
        guard let window = panelController?.view.window else { return }
        panelResizeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification, object: window, queue: .main
        ) { [weak self] _ in
            guard let self, !self.resizingPanel else { return }
            self.anchorPanel()
        }
        DispatchQueue.main.async { [weak self] in self?.anchorPanel() }
        watchOutsideClicks()
    }

    func watchOutsideClicks() {
        stopWatchingOutsideClicks()
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        // Mouse events in other apps never reach the accessory app's local event loop.
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            self?.popover.performClose(nil)
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            guard let self, self.popover.isShown else { return event }
            // Preserve panel controls and let the status button handle its own toggle.
            if event.window !== self.panelController?.view.window,
               event.window !== self.statusItem.button?.window,
               NSApp.modalWindow == nil, !(event.window is NSPanel) {
                self.popover.performClose(nil)
            }
            return event
        }
    }

    func stopWatchingOutsideClicks() {
        if let monitor = outsideClickMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = localClickMonitor { NSEvent.removeMonitor(monitor) }
        outsideClickMonitor = nil
        localClickMonitor = nil
    }

    func popoverWillClose(_ notification: Notification) {
        // Settings save as the panel closes, like System Settings; Cancel is the way out.
        if panelModel.editing != nil { finishSettings(save: true) }
        stopWatchingOutsideClicks()
        if let observer = panelResizeObserver {
            NotificationCenter.default.removeObserver(observer)
            panelResizeObserver = nil
        }
    }

    func showSettings() {
        popover.performClose(nil)
        rebuildMenu()
        guard let button = statusItem.button else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: button)
    }

    /// Capture the real views with real usage, in an offscreen window without taking focus.
    func captureLivePanelIfRequested() {
        guard !capturedLivePanel, !panelModel.activityReading, panelModel.activity != nil, !refreshing,
              let flag = CommandLine.arguments.firstIndex(of: "--capture-live"),
              CommandLine.arguments.indices.contains(flag + 1) else { return }
        capturedLivePanel = true
        let folder = URL(fileURLWithPath: CommandLine.arguments[flag + 1])
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
            func capture(_ view: UsagePanel, appearance: NSAppearance.Name, name: String) {
                let host = NSHostingView(rootView: view)
                host.appearance = NSAppearance(named: appearance)
                host.frame = NSRect(x: 0, y: 0, width: 360, height: host.fittingSize.height)
                let window = NSWindow(contentRect: host.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host
                window.appearance = host.appearance
                host.layoutSubtreeIfNeeded()
                if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    try? bitmap.representation(using: .png, properties: [:])?
                        .write(to: folder.appendingPathComponent(name + ".png"))
                }
                window.contentView = nil
            }

            let selectedPeriod = panelModel.selectedPeriod
            for period in ActivityPeriod.allCases {
                panelModel.selectedPeriod = period
                for (mode, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
                    capture(UsagePanel(model: panelModel), appearance: appearance,
                            name: "usage-bar-live-\(mode)\(period == .day ? "" : "-" + period.rawValue)")
                }
                capture(UsagePanel(model: panelModel, activityExpanded: true), appearance: .darkAqua,
                        name: "usage-bar-history-\(period.rawValue)")
            }
            panelModel.selectedPeriod = .week
            capture(UsagePanel(model: panelModel, activityExpanded: true, periodOffset: 1, metric: .cost),
                    appearance: .darkAqua, name: "usage-bar-history-previous-week-cost")
            panelModel.selectedPeriod = selectedPeriod
            if let image = statusItem.button?.image, let tiff = image.tiffRepresentation,
               let bitmap = NSBitmapImageRep(data: tiff) {
                try? bitmap.representation(using: .png, properties: [:])?
                    .write(to: folder.appendingPathComponent("usage-bar-status.png"))
            }
        }
    }

    // MARK: - First run

    private static let firstRunKey = "did-show-first-run-welcome"

    func showFirstRunWelcomeIfNeeded() {
        guard ProcessInfo.processInfo.environment["DEBUG_SHOOT"] != "1",
              ProcessInfo.processInfo.environment["DEBUG_SWITCH"] == nil,
              !defaults.bool(forKey: Self.firstRunKey) else { return }
        defaults.set(true, forKey: Self.firstRunKey)

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Usage Bar is in the menu bar"
        alert.informativeText = """
        There is no Dock icon. Look for “Usage” in the top-right of your screen (near the clock / Control Center).

        Click it, then choose Add account… to connect Claude Code, Codex, Grok, or Kimi.

        Tip: drag the app into Applications before opening it, so it stays after you eject the installer.
        """
        alert.addButton(withTitle: "Show me")
        alert.addButton(withTitle: "Got it")
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            // Pop the status-item menu so the user can see where the app lives.
            statusItem.button?.performClick(nil)
        }
    }

    // MARK: - Menu

    func menuWillOpen(_ menu: NSMenu) {
        menuOpen = true
        if let lastRefresh, Date().timeIntervalSince(lastRefresh) < 30 { return }
        refresh()
    }

    func menuDidClose(_ menu: NSMenu) {
        menuOpen = false
        if menuNeedsRebuild {
            menuNeedsRebuild = false
            rebuildMenu()
        }
    }

    func rebuildMenu() {
        if menuOpen {
            menuNeedsRebuild = true
            updateOpenMenu()
            return
        }
        menu.removeAllItems()
        if let email = unknownClaudeEmail {
            let detected = NSMenuItem(title: "Save new Claude login — \(email)…",
                                      action: #selector(addClaudeAccount), keyEquivalent: "")
            detected.target = self
            menu.addItem(detected)
            menu.addItem(.separator())
        }

        let workspaceMenu = NSMenuItem(title: "Show in menu bar", action: nil, keyEquivalent: "")
        let choices = NSMenu()
        for workspace in workspaces {
            let item = NSMenuItem(title: workspace.name, action: #selector(selectMenuWorkspace(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = workspace.id
            item.state = workspace.id == WorkspaceStore.selected(defaults, in: workspaces) ? .on : .off
            choices.addItem(item)
        }
        workspaceMenu.submenu = choices
        menu.addItem(workspaceMenu)
        menu.addItem(.separator())
        let refreshItem = NSMenuItem(title: refreshing ? "Refreshing…" : "Refresh all",
                                     action: #selector(refreshNow), keyEquivalent: "r")
        refreshItem.target = self
        refreshItem.isEnabled = !refreshing
        if let lastRefresh { refreshItem.toolTip = "Updated \(Render.shortTime(lastRefresh))" }
        menu.addItem(refreshItem)

        let launch = NSMenuItem(title: "Launch at login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        launch.target = self
        launch.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(launch)
        let updates = NSMenuItem(title: "Check for updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        updates.target = self
        menu.addItem(updates)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Usage Bar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc private func selectMenuWorkspace(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        setMenuWorkspace(id)
    }

    func setMenuWorkspace(_ id: String) {
        guard workspaces.contains(where: { $0.id == id }) else { return }
        defaults.set(id, forKey: WorkspaceStore.selectionKey)
        updateStatusButton()
        rebuildMenu()
    }

    func accountItem(_ profile: AccountProfile, activeClaude: String?) -> NSMenuItem {
        let action = profile.supportsSwitching ? #selector(switchClaude(_:)) : #selector(viewUsageOnly(_:))
        let item = NSMenuItem(title: profile.name, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = profile.id
        item.attributedTitle = Render.accountTitle(profile: profile, state: usage[profile.id])
        item.state = profile.supportsSwitching && profile.name == activeClaude ? .on : .off
        item.toolTip = profile.supportsSwitching
            ? (profile.name == activeClaude ? "Active Claude Code account" : "Switch to \(profile.name)")
            : "Usage only"
        return item
    }

    func manageAccountsItem(_ profiles: [AccountProfile], activeClaude: String?) -> NSMenuItem {
        let root = NSMenuItem(title: "Manage accounts", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for profile in profiles where !(profile.provider == .claude && profile.name == activeClaude) {
            let remove = NSMenuItem(title: "Remove \(profile.provider.title) — \(profile.name)…",
                                    action: #selector(removeAccount(_:)), keyEquivalent: "")
            remove.target = self
            remove.representedObject = profile.id
            submenu.addItem(remove)
        }
        root.submenu = submenu
        return root
    }

    func addAccountItem() -> NSMenuItem {
        let root = NSMenuItem(title: "Add account…", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        let claude = NSMenuItem(title: "Add Claude Code account…", action: #selector(addClaudeAccount), keyEquivalent: "")
        claude.target = self
        submenu.addItem(claude)
        submenu.addItem(.separator())
        addProviderActions(.codex, to: submenu)
        submenu.addItem(.separator())
        addProviderActions(.grok, to: submenu)
        submenu.addItem(.separator())
        addProviderActions(.kimi, to: submenu)
        root.submenu = submenu
        return root
    }

    func addProviderActions(_ provider: Provider, to menu: NSMenu) {
        let current = NSMenuItem(title: "Add current \(provider.title) login…",
                                 action: #selector(addCurrentProvider(_:)), keyEquivalent: "")
        current.target = self
        current.representedObject = provider.rawValue
        menu.addItem(current)
        let another = NSMenuItem(title: "Sign in to another \(provider.title) account…",
                                 action: #selector(addAnotherProvider(_:)), keyEquivalent: "")
        another.target = self
        another.representedObject = provider.rawValue
        menu.addItem(another)
    }

    func updateOpenMenu() {
        let profiles = Dictionary(uniqueKeysWithValues: AccountStore.accounts().map { ($0.id, $0) })
        let activeClaude = AccountStore.activeClaudeAccount()
        for item in menu.items {
            guard let id = item.representedObject as? String, let profile = profiles[id] else { continue }
            item.attributedTitle = Render.accountTitle(profile: profile, state: usage[id])
            item.state = profile.supportsSwitching && profile.name == activeClaude ? .on : .off
        }
    }

    // MARK: - Actions

    @objc func refreshNow() { refresh() }

    @objc func checkForUpdates() { Updater.shared.checkForUpdates() }

    @objc func switchClaude(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let profile = AccountStore.accounts().first(where: { $0.id == id && $0.provider == .claude }),
              profile.name != AccountStore.activeClaudeAccount() else { return }
        performClaudeSwitch(to: profile.name)
    }

    @objc func viewUsageOnly(_ sender: NSMenuItem) {}

    func performClaudeSwitch(to name: String) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (ok, output) = AccountStore.switchClaude(to: name)
            DispatchQueue.main.async {
                if ok {
                    AccountStore.notify(title: "Claude account switched",
                                        message: "New sessions and agents now use \(name).")
                } else {
                    self?.errorAlert("Claude account switch failed", output.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                self?.refresh()
            }
        }
    }

    @objc func addClaudeAccount() {
        guard let name = askForName(title: "Add Claude Code account",
            detail: unknownClaudeEmail.map { "Current login: \($0)" }
                ?? "Sign in with Claude Code first, then save the current login here.") else { return }
        guard !AccountStore.claudeAccounts().contains(name) else {
            errorAlert("Account already added", "A Claude Code account named \(name) already exists.")
            return
        }
        let (ok, output) = AccountStore.snapshotClaude(name)
        if ok {
            if let email = unknownClaudeEmail { defaults.set(email, forKey: "email-\(name)") }
            unknownClaudeEmail = nil
            refresh()
        } else {
            errorAlert("Claude account wasn’t added", output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    @objc func addCurrentProvider(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let provider = Provider(rawValue: raw) else { return }
        let isAuthenticated: Bool
        if provider == .kimi {
            let home = AccountStore.defaultHome(provider)
            let current = AccountProfile(id: "kimi:current-login-check", provider: .kimi,
                name: "Current", homePath: home.path, usesCurrentHome: true)
            isAuthenticated = AccountStore.isSignedIn(current) && AccountStore.executable("kimi") != nil
        } else {
            let auth = AccountStore.defaultHome(provider).appendingPathComponent("auth.json")
            isAuthenticated = FileManager.default.fileExists(atPath: auth.path)
        }
        guard isAuthenticated else {
            errorAlert("No \(provider.title) login found", "Sign in with the \(provider.title) CLI, then try again.")
            return
        }
        guard let name = askForName(title: "Add current \(provider.title) login",
                                    detail: "Name this account so you can recognize it in Usage Bar.") else { return }
        do {
            _ = try AccountStore.add(provider: provider, name: name, currentHome: true)
            refresh()
        } catch { errorAlert("Account wasn’t added", error.localizedDescription) }
    }

    @objc func addAnotherProvider(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let provider = Provider(rawValue: raw) else { return }
        guard let name = askForName(title: "Add another \(provider.title) account",
                                    detail: "Usage Bar will open an isolated CLI sign-in in Terminal.") else { return }
        do {
            let profile = try AccountStore.add(provider: provider, name: name, currentHome: false)
            launchSignIn(profile)
            refresh()
        } catch { errorAlert("Account wasn’t added", error.localizedDescription) }
    }

    func launchSignIn(_ profile: AccountProfile) {
        guard let variable = profile.provider.homeVariable, let home = profile.homePath,
              let executable = AccountStore.executable(profile.provider == .codex ? "codex" : profile.provider == .grok ? "grok" : "kimi") else {
            errorAlert("CLI not found", "Install the \(profile.provider.title) CLI, then try again.")
            return
        }
        func shellQuote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let command: String
        if profile.provider == .codex {
            command = "env \(variable)=\(shellQuote(home)) \(shellQuote(executable)) login"
        } else {
            command = "env \(variable)=\(shellQuote(home)) \(shellQuote(executable))"
        }
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        _ = AccountStore.run("/usr/bin/osascript", ["-e",
            "tell application \"Terminal\" to do script \"\(escaped)\""])
    }

    @objc func removeAccount(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let profile = AccountStore.accounts().first(where: { $0.id == id }) else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Remove \(profile.name)?"
        alert.informativeText = profile.provider == .claude
            ? "This removes the saved Claude credential snapshot. The login itself stays signed in."
            : "This removes the account from Usage Bar. Its CLI login files stay on this Mac."
        alert.addButton(withTitle: "Remove account")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try AccountStore.remove(profile)
            defaults.removeObject(forKey: "email-\(profile.name)")
            usage.removeValue(forKey: id)
            updateStatusButton()
            rebuildMenu()
        } catch { errorAlert("Account wasn’t removed", error.localizedDescription) }
    }

    @objc func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { errorAlert("Launch at login couldn’t be changed", error.localizedDescription) }
        rebuildMenu()
    }

    func askForName(title: String, detail: String) -> String? {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "Account name"
        alert.accessoryView = field
        alert.addButton(withTitle: "Add account")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 40 else {
            errorAlert("Enter an account name", "Use 1–40 characters.")
            return nil
        }
        return name
    }

    func errorAlert(_ title: String, _ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }

    // MARK: - Visual proof hook

    func debugShoot() {
        let demoProfiles = [
            AccountProfile.claude("Personal"),
            AccountProfile.claude("Work"),
            AccountProfile(id: "demo:codex", provider: .codex, name: "Personal", homePath: nil, usesCurrentHome: true),
            AccountProfile(id: "demo:grok", provider: .grok, name: "Personal", homePath: nil, usesCurrentHome: true),
            AccountProfile(id: "demo:kimi", provider: .kimi, name: "Personal", homePath: nil, usesCurrentHome: true),
        ]
        let now = Date()
        let demoUsage: [String: UsageState] = [
            demoProfiles[0].id: .fresh(ProviderUsage(windows: [
                UsageWindow(label: "5 hours", shortLabel: "5h", usedPercent: 12, resetsAt: now.addingTimeInterval(8_400), durationMinutes: 300),
                UsageWindow(label: "Weekly", shortLabel: "W", usedPercent: 41, resetsAt: now.addingTimeInterval(345_600), durationMinutes: 10_080),
            ], fetchedAt: now)),
            demoProfiles[1].id: .fresh(ProviderUsage(windows: [
                UsageWindow(label: "5 hours", shortLabel: "5h", usedPercent: 33, resetsAt: now.addingTimeInterval(12_600), durationMinutes: 300),
                UsageWindow(label: "Weekly", shortLabel: "W", usedPercent: 55, resetsAt: now.addingTimeInterval(432_000), durationMinutes: 10_080),
            ], fetchedAt: now)),
            demoProfiles[2].id: .fresh(ProviderUsage(windows: [
                UsageWindow(label: "Weekly", shortLabel: "W", usedPercent: 68, resetsAt: now.addingTimeInterval(259_200), durationMinutes: 10_080),
            ], fetchedAt: now)),
            demoProfiles[3].id: .stale(ProviderUsage(windows: [
                UsageWindow(label: "Weekly", shortLabel: "W", usedPercent: 92, resetsAt: now.addingTimeInterval(172_800), durationMinutes: 10_080),
            ], fetchedAt: now.addingTimeInterval(-900)), "Offline"),
            demoProfiles[4].id: .stale(ProviderUsage(windows: [
                UsageWindow(label: "5 hours", shortLabel: "5h", usedPercent: 100, resetsAt: now.addingTimeInterval(-300), durationMinutes: 300),
                UsageWindow(label: "Weekly", shortLabel: "W", usedPercent: 33, resetsAt: now.addingTimeInterval(345_600), durationMinutes: 10_080),
            ], fetchedAt: now.addingTimeInterval(-900)), "Sign in to Kimi Code again"),
        ]
        let liveProof = ProcessInfo.processInfo.environment["DEBUG_LIVE_SHOOT"] == "1"
        let proofProfiles = liveProof ? AccountStore.accounts() : demoProfiles
        let proofUsage = liveProof ? self.usage : demoUsage
        let proofActiveClaude = liveProof ? AccountStore.activeClaudeAccount() : demoProfiles.first?.name

        func bitmap(size: NSSize, appearance: NSAppearance.Name, background: NSColor,
                    draw: @escaping (NSRect) -> Void, path: String) {
            let scale: CGFloat = 2
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0) else { return }
            rep.size = size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
                let rect = NSRect(origin: .zero, size: size)
                background.setFill(); rect.fill(); draw(rect)
            }
            NSGraphicsContext.restoreGraphicsState()
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }

        for (suffix, appearance, background) in [
            ("dark", NSAppearance.Name.darkAqua, NSColor(calibratedWhite: 0.10, alpha: 1)),
            ("light", NSAppearance.Name.aqua, NSColor(calibratedWhite: 0.94, alpha: 1)),
        ] {
            let statusProfile = proofProfiles.first { $0.provider == .claude }
            let status = Render.statusText(usage: statusProfile.flatMap { proofUsage[$0.id]?.usage }, stale: false)
            bitmap(size: NSSize(width: status.size.width + 16, height: 28), appearance: appearance,
                   background: background, draw: { rect in
                status.draw(at: NSPoint(x: 8, y: (rect.height - status.size.height) / 2),
                            from: .zero, operation: .sourceOver, fraction: 1)
            }, path: "/tmp/usage-bar-status-\(suffix).png")

            let sectionFont = NSFont.systemFont(ofSize: 13, weight: .regular)
            let width: CGFloat = 360
            let rows = Dictionary(uniqueKeysWithValues: proofProfiles.map {
                ($0.id, Render.accountTitle(profile: $0, state: proofUsage[$0.id]))
            })
            let rowHeight = rows.values.reduce(CGFloat(0)) { $0 + ceil($1.size().height) + 18 }
            let totalHeight = rowHeight + 3 * 28 + 168
            bitmap(size: NSSize(width: width, height: totalHeight), appearance: appearance,
                   background: background, draw: { rect in
                var y = rect.height - 26
                for provider in Provider.allCases {
                    let heading = NSAttributedString(string: provider.title, attributes: [
                        .font: sectionFont, .foregroundColor: NSColor.secondaryLabelColor])
                    heading.draw(at: NSPoint(x: 16, y: y)); y -= 24
                    for profile in proofProfiles where profile.provider == provider {
                        guard let row = rows[profile.id] else { continue }
                        if profile.provider == .claude && profile.name == proofActiveClaude {
                            NSAttributedString(string: "✓", attributes: [
                                .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor,
                            ]).draw(at: NSPoint(x: 10, y: y - 12))
                        }
                        row.draw(at: NSPoint(x: 28, y: y - row.size().height + 10))
                        y -= ceil(row.size().height) + 18
                    }
                }
                NSColor.separatorColor.setFill()
                NSRect(x: 0, y: 148, width: width, height: 1).fill()
                let footerAttributes: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor,
                ]
                NSAttributedString(string: "Add account…", attributes: footerAttributes)
                    .draw(at: NSPoint(x: 16, y: 120))
                NSAttributedString(string: "Refresh all", attributes: footerAttributes)
                    .draw(at: NSPoint(x: 16, y: 94))
                NSAttributedString(string: "Manage accounts", attributes: footerAttributes)
                    .draw(at: NSPoint(x: 16, y: 68))
                NSAttributedString(string: "✓   Launch at login", attributes: footerAttributes)
                    .draw(at: NSPoint(x: 16, y: 42))
                NSAttributedString(string: "Check for Updates…", attributes: footerAttributes)
                    .draw(at: NSPoint(x: 16, y: 16))
            }, path: "/tmp/usage-bar-menu-\(suffix).png")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
