import AppKit
import ServiceManagement
import OSLog

/// Hides menu bar icons with a divider item.
///
/// Layout (right to left): [system items] [toggle] [divider] [hidden icons...]
/// When collapsed, the divider gets a very large length, which pushes every
/// icon at its left off the screen. Cmd-drag icons to the left of the divider
/// to hide them.
@MainActor
final class MenuBarController: NSObject {
    private let logger = Logger(subsystem: "com.randomradio.swissroll", category: "activation")
    private static let collapsedLength: CGFloat = 2_000
    private static let dividerPositionKey = "NSStatusItem Preferred Position swissroll.divider"
    private static let autoCollapseKey = "autoCollapseSeconds"
    private static let autoCollapseChoices = [0, 5, 10, 30, 60]

    private let toggle: NSStatusItem
    private let divider: NSStatusItem
    private let hiddenPanel = HiddenItemsPanel()
    private let iconOrder = IconOrder()
    private var settingsWindow: IconSettingsWindow?
    private var resolvedNames: [String: String] = [:]
    private var resolvedNameFrames: [String: CGRect] = [:]
    private var nameWorker: Task<[String: String], Never>?
    private var isCollapsed = false
    private var savedDividerPosition: Double?
    private var collapseTask: Task<Void, Never>?
    private var interactionTask: Task<Void, Never>?
    private var revealedItems: Set<CGWindowID> = []
    private var restoringItems: Set<CGWindowID> = []
    private var returnPositions: [CGWindowID: IconReturnPosition] = [:]
    private var layoutGeneration = 0

    private var autoCollapseSeconds: Int {
        get { UserDefaults.standard.object(forKey: Self.autoCollapseKey) as? Int ?? 10 }
        set { UserDefaults.standard.set(newValue, forKey: Self.autoCollapseKey) }
    }

    override init() {
        let defaults = UserDefaults.standard
        // AppKit reads saved positions while creating each status item.
        let toggleKey = "NSStatusItem Preferred Position swissroll.toggle"
        if defaults.object(forKey: toggleKey) == nil {
            defaults.set(0.0, forKey: toggleKey)
        }
        // AppKit measures these positions from the right edge. A missing or
        // reversed divider position can push our own button off the display.
        let togglePosition = defaults.double(forKey: toggleKey)
        if defaults.double(forKey: Self.dividerPositionKey) <= togglePosition {
            defaults.set(togglePosition + 1, forKey: Self.dividerPositionKey)
        }
        defaults.set(true, forKey: "NSStatusItem Visible swissroll.toggle")
        defaults.set(true, forKey: "NSStatusItem Visible swissroll.divider")
        toggle = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        toggle.autosaveName = "swissroll.toggle"
        // macOS 26 fixes a hosted status item's width at creation time.
        divider = NSStatusBar.system.statusItem(withLength: Self.collapsedLength)
        divider.autosaveName = "swissroll.divider"
        super.init()

        if let button = toggle.button {
            button.target = self
            button.action = #selector(toggleClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "Click: hidden icons. Option-click: show originals. Right-click: settings."
        }
        divider.button?.image = Self.dividerImage
        divider.button?.toolTip = "Cmd-drag icons to the left of this line to hide them."
        hiddenPanel.onSelect = { [weak self] item in self?.activate(item) }
        hiddenPanel.onReveal = { [weak self] item in self?.moveIcon(item, reveal: true) }
        hiddenPanel.onSettings = { [weak self] in self?.showSettings() }

        // Wait one run loop so the status item windows have their frames.
        DispatchQueue.main.async { [weak self] in self?.collapse() }
        updateToggleIcon()
    }

    // MARK: - Show / hide

    func present() {
        collapse()
        showItems()
    }

    private func collapse() {
        collapseTask?.cancel()
        hiddenPanel.hide()
        // If the user dragged the divider to the right of the toggle,
        // collapsing would also hide the toggle. Do not do that.
        guard !divider.isVisible || dividerIsLeftOfToggle else { return }
        isCollapsed = true
        divider.button?.image = nil
        divider.length = Self.collapsedLength
        if let savedDividerPosition {
            UserDefaults.standard.set(savedDividerPosition, forKey: Self.dividerPositionKey)
            self.savedDividerPosition = nil
        }
        divider.isVisible = true
        updateToggleIcon()
        if interactionTask == nil, !revealedItems.isEmpty {
            interactionTask = Task {
                defer { interactionTask = nil }
                for id in revealedItems { await restoreItem(id) }
            }
        }
    }

    private func expand() {
        isCollapsed = false
        if #available(macOS 26.0, *) {
            // Hiding a hosted status item removes its saved position.
            savedDividerPosition = UserDefaults.standard.double(forKey: Self.dividerPositionKey)
            divider.isVisible = false
        } else {
            divider.length = NSStatusItem.variableLength
        }
        divider.button?.image = Self.dividerImage
        updateToggleIcon()
        scheduleAutoCollapse()
    }

    private func scheduleAutoCollapse() {
        collapseTask?.cancel()
        let seconds = autoCollapseSeconds
        guard seconds > 0 else { return }
        collapseTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.collapse()
        }
    }

    private var dividerIsLeftOfToggle: Bool {
        guard let d = divider.button?.window?.frame,
              let t = toggle.button?.window?.frame else { return true }
        return d.maxX <= t.minX + 1
    }

    private func updateToggleIcon() {
        toggle.button?.image = isCollapsed ? Self.collapsedIcon : Self.expandedIcon
    }

    private static let collapsedIcon = statusIcon(collapsed: true)
    private static let expandedIcon = statusIcon(collapsed: false)

    private static func statusIcon(collapsed: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 27, height: 18), flipped: false) { _ in
            NSColor.black.setStroke()
            let roll = NSBezierPath(ovalIn: NSRect(x: 1, y: 2, width: 14, height: 14))
            roll.lineWidth = 1.5
            roll.stroke()

            let spiral = NSBezierPath()
            for step in 0...48 {
                let fraction = CGFloat(step) / 48
                let angle = -.pi / 2 + fraction * .pi * 3.5
                let radius = 5.4 - fraction * 4.7
                let point = NSPoint(x: 8 + radius * cos(angle), y: 9 + radius * sin(angle))
                if step == 0 { spiral.move(to: point) } else { spiral.line(to: point) }
            }
            spiral.lineWidth = 1.6
            spiral.lineCapStyle = .round
            spiral.lineJoinStyle = .round
            spiral.stroke()

            let arrow = NSBezierPath()
            let tip: CGFloat = collapsed ? 19 : 24
            let tail: CGFloat = collapsed ? 24 : 19
            arrow.move(to: NSPoint(x: tail, y: 5))
            arrow.line(to: NSPoint(x: tip, y: 9))
            arrow.line(to: NSPoint(x: tail, y: 13))
            arrow.lineWidth = 1.8
            arrow.lineCapStyle = .round
            arrow.lineJoinStyle = .round
            arrow.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = collapsed ? "Show icons" : "Hide icons"
        return image
    }

    // MARK: - Actions

    @objc private func toggleClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu()
        } else if event?.modifierFlags.contains(.option) == true {
            if isCollapsed { expand() } else { collapse() }
        } else if hiddenPanel.isVisible {
            hiddenPanel.hide()
        } else {
            present()
        }
    }

    private func moveIcon(_ item: HiddenItem, reveal: Bool) {
        guard !item.isManagedBySystem else { return }
        guard AXIsProcessTrusted() else {
            requestAccessibility()
            refreshSettings(message: "Allow Accessibility to change icon visibility.")
            return
        }
        guard interactionTask == nil else {
            if settingsWindow?.window?.isVisible == true {
                refreshSettings(message: "Another icon is still in use. Close its menu, then try again.")
            } else {
                showActivationAlert(message: "Another icon is still in use.\nClose its menu before moving an icon.")
            }
            return
        }
        settingsWindow?.setBusy(true)
        layoutGeneration += 1
        interactionTask = Task {
            var message: String?
            defer {
                interactionTask = nil
                settingsWindow?.setBusy(false)
                refreshSettings(message: message)
            }
            let target = HiddenItems.ownItem(reveal ? "swissroll.toggle" : "swissroll.divider")
            guard let current = HiddenItems.find(item.windowID), let target,
                  current.orderKey == item.orderKey,
                  await HiddenItems.moveAdjacent(current, to: target, side: reveal ? .right : .left) else {
                message = "Could not confirm the move. The list shows current positions. Make sure the menu bar is visible, then try again."
                if settingsWindow?.window?.isVisible != true { showActivationAlert() }
                return
            }
            revealedItems.remove(item.windowID)
            returnPositions.removeValue(forKey: item.windowID)
            message = reveal ? "Icon is now in the menu bar." : "Icon is now hidden with Swissroll."
        }
    }

    private func orderedSnapshot() throws -> MenuBarSnapshot {
        let snapshot = try HiddenItems.snapshot()
        iconOrder.update(snapshot.items)
        return MenuBarSnapshot(items: iconOrder.sorted(snapshot.items), hiddenIDs: snapshot.hiddenIDs)
    }

    private func iconNames(_ items: [HiddenItem]) -> [CGWindowID: String] {
        var appNames: [String: String] = [:]
        for app in NSWorkspace.shared.runningApplications {
            if let bundle = app.bundleIdentifier, let name = app.localizedName { appNames[bundle] = name }
        }
        var unnamed = 0
        return Dictionary(uniqueKeysWithValues: items.map { item in
            var name = (resolvedNameFrames[item.orderKey] == item.frame ? resolvedNames[item.orderKey] : nil)
                ?? item.displayName(appNames: appNames)
            if name == "Unnamed icon", let app = NSRunningApplication(processIdentifier: item.ownerPID),
               app.bundleIdentifier != "com.apple.controlcenter", let owner = app.localizedName {
                name = owner
            }
            if name == "Unnamed icon" {
                unnamed += 1
                name = "Unnamed icon \(unnamed)"
            }
            return (item.windowID, name)
        })
    }

    private func loadNames(_ items: [HiddenItem]) {
        guard nameWorker == nil, interactionTask == nil, AXIsProcessTrusted() else { return }
        let generation = layoutGeneration
        let currentKeys = Set(items.map(\.orderKey))
        resolvedNames = resolvedNames.filter { currentKeys.contains($0.key) }
        resolvedNameFrames = resolvedNameFrames.filter { currentKeys.contains($0.key) }
        let runningApps = NSWorkspace.shared.runningApplications
        var appNames: [String: String] = [:]
        for app in runningApps {
            if let bundle = app.bundleIdentifier, let name = app.localizedName { appNames[bundle] = name }
        }
        let unchecked = items.filter {
            resolvedNameFrames[$0.orderKey] != $0.frame && $0.displayName(appNames: appNames) == "Unnamed icon"
        }
        guard !unchecked.isEmpty else { return }
        let apps = runningApps
            .filter { $0.bundleIdentifier != "com.apple.controlcenter" && $0.processIdentifier != getpid()
                && $0.isFinishedLaunching && !$0.isTerminated
                && ($0.activationPolicy != .prohibited || $0.bundleURL?.pathExtension == "app") }
            .sorted { $0.activationPolicy.rawValue > $1.activationPolicy.rawValue }
            .compactMap { app -> IconApplication? in
                guard let name = app.localizedName else { return nil }
                var displayName = name
                if app.bundleIdentifier == "com.apple.TextInputMenuAgent" {
                    displayName = "Input Sources"
                } else if name.localizedCaseInsensitiveContains("helper"), let url = app.bundleURL {
                    var parent = url.deletingLastPathComponent()
                    while parent.path != "/" {
                        if parent.pathExtension == "app", let bundle = Bundle(url: parent) {
                            displayName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                                ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? name
                        }
                        parent.deleteLastPathComponent()
                    }
                }
                return IconApplication(pid: app.processIdentifier, name: displayName)
            }
        let worker = Task.detached(priority: .utility) { IconNames.resolve(unchecked, applications: apps) }
        nameWorker = worker
        Task { [weak self] in
            let names = await worker.value
            guard let self else { return }
            nameWorker = nil
            guard generation == layoutGeneration, interactionTask == nil else { return }
            // Ignore geometry that changed during lookup; a move can put a
            // different icon into the same position while AX is responding.
            let current = (try? HiddenItems.snapshot().items) ?? []
            for item in unchecked where current.contains(where: {
                $0.orderKey == item.orderKey && $0.frame == item.frame
            }) {
                if let name = names[item.orderKey] {
                    resolvedNames[item.orderKey] = name
                    resolvedNameFrames[item.orderKey] = item.frame
                }
            }
            let labels = iconNames(iconOrder.sorted(current))
            hiddenPanel.updateNames(labels)
            settingsWindow?.updateNames(labels)
        }
    }

    @objc private func showSettings() {
        collapse()
        if settingsWindow == nil {
            let settings = IconSettingsWindow()
            settings.onRefresh = { [weak self] in self?.refreshSettings() }
            settings.onChange = { [weak self] item, hidden in self?.moveIcon(item, reveal: !hidden) }
            settings.onAccessibility = { [weak self] in self?.requestAccessibility() }
            settings.onScreenRecording = { [weak self] in self?.requestScreenRecording() }
            settingsWindow = settings
        }
        let alreadyKey = settingsWindow?.window?.isKeyWindow == true
        settingsWindow?.show()
        if alreadyKey { refreshSettings() } // Otherwise windowDidBecomeKey refreshes it.
    }

    private func refreshSettings(message: String? = nil) {
        guard let settingsWindow, settingsWindow.window?.isVisible == true else { return }
        let allowed = CGPreflightScreenCaptureAccess()
        do {
            let snapshot = try orderedSnapshot()
            settingsWindow.update(items: snapshot.items, hiddenIDs: snapshot.hiddenIDs.union(revealedItems),
                                  names: iconNames(snapshot.items), accessibilityAllowed: AXIsProcessTrusted(),
                                  recordingAllowed: allowed, message: message)
            loadNames(snapshot.items)
        } catch {
            settingsWindow.update(items: [], hiddenIDs: [], names: [:], accessibilityAllowed: AXIsProcessTrusted(),
                                  recordingAllowed: allowed, message: allowed
                ? "The menu bar is not ready. Show the menu bar, then select Refresh."
                : "Allow Screen Recording so Swissroll can identify and display your menu bar icons.")
        }
    }

    private func activate(_ item: HiddenItem) {
        logger.notice("Activate window \(item.windowID); accessibility=\(AXIsProcessTrusted())")
        guard AXIsProcessTrusted() else {
            requestAccessibility()
            return
        }
        guard interactionTask == nil else {
            showActivationAlert(message: "Another icon is still in use.\nClose its menu before opening this icon.")
            return
        }
        guard let visibleToggle = HiddenItems.ownItem("swissroll.toggle"), HiddenItems.isVisible(visibleToggle) else {
            showActivationAlert(message: "The menu bar is not visible.\nLeave full screen, then try again.", retry: true)
            return
        }
        layoutGeneration += 1
        interactionTask = Task {
            defer { interactionTask = nil }
            guard let originalItems = try? HiddenItems.scan(),
                  let original = originalItems.first(where: { $0.orderKey == item.orderKey }) else {
                showActivationAlert()
                return
            }
            if returnPositions[item.windowID] == nil {
                returnPositions[item.windowID] = IconReturnPosition(item: original, items: originalItems)
            }
            // Track the attempt before moving: WindowServer can complete a
            // drag even if confirmation times out.
            revealedItems.insert(item.windowID)
            guard let toggle = HiddenItems.ownItem("swissroll.toggle"),
                  await HiddenItems.moveAdjacent(original, to: toggle, side: .right) else {
                logger.error("Reveal failed for window \(item.windowID)")
                if isCollapsed { await restoreItem(item.windowID) }
                showActivationAlert()
                return
            }
            let baseline = HiddenItems.visibleInterfaceWindows()
            guard let current = await HiddenItems.click(original) else {
                logger.error("Click cancelled for window \(item.windowID)")
                if isCollapsed { await restoreItem(item.windowID) }
                showActivationAlert(message: "The menu bar changed.\nSelect the icon again.", retry: true)
                return
            }
            logger.notice("Revealed window \(current.windowID), clickPosted=true, x=\(current.frame.minX)")
            if await waitForInterfaceToClose(near: current, baseline: baseline), isCollapsed {
                await restoreItem(item.windowID)
            }
        }
    }

    private func waitForInterfaceToClose(near item: HiddenItem, baseline: [CGWindowID: CGRect]) async -> Bool {
        var interfaceIDs: Set<CGWindowID> = []
        var quietChecks = 0
        let start = ContinuousClock.now
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            let windows = HiddenItems.visibleInterfaceWindows()
            for (id, frame) in windows where baseline[id] == nil {
                if HiddenItems.isInterface(frame, near: item.frame) { interfaceIDs.insert(id) }
            }
            let stillOpen = interfaceIDs.contains { windows[$0] != nil }
            quietChecks = stillOpen || HiddenItems.mouseDown ? 0 : quietChecks + 1
            // Allow delayed popovers to appear, and debounce their dismissal.
            let elapsed = start.duration(to: .now)
            if (!interfaceIDs.isEmpty || elapsed >= .seconds(2)), quietChecks >= 2 { return true }
            // A persistent app window must not lock the whole manager. Leave
            // the icon visible and retry cleanup on the next explicit open.
            if elapsed >= .seconds(120) { return false }
        }
        return false
    }

    private func restoreItem(_ id: CGWindowID) async {
        guard revealedItems.contains(id), !restoringItems.contains(id),
              let divider = HiddenItems.ownItem("swissroll.divider") else { return }
        guard let item = HiddenItems.find(id) else {
            revealedItems.remove(id)
            returnPositions.removeValue(forKey: id)
            return
        }
        let hiddenItems = (try? HiddenItems.scan()) ?? []
        let destination = returnPositions[id]?.destination(in: hiddenItems, divider: divider)
            ?? (divider, HiddenItems.MoveSide.left)
        if HiddenItems.adjacent(item.frame, to: destination.0.frame, side: destination.1) {
            revealedItems.remove(id)
            returnPositions.removeValue(forKey: id)
            return
        }
        restoringItems.insert(id)
        layoutGeneration += 1
        let restored = await HiddenItems.moveAdjacent(item, to: destination.0, side: destination.1)
        restoringItems.remove(id)
        if restored {
            revealedItems.remove(id)
            returnPositions.removeValue(forKey: id)
        }
        logger.notice("Restore window \(id); success=\(restored)")
        if !restored { showActivationAlert(message: "Could not restore the icon's position.\nShow the original icons to adjust it.") }
    }

    private func requestAccessibility() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    private func showActivationAlert(message: String = "Could not open this icon.\nYou can use its original menu bar icon.",
                                     retry: Bool = false) {
        guard let button = toggle.button else { return }
        hiddenPanel.show(items: [], below: button, emptyText: message,
                         emptyAction: (retry ? "Try Again" : "Show Original Icons", { [weak self] in
                             if retry { self?.present() } else { self?.expand() }
                         }))
    }

    @objc private func toggleExpanded() {
        if isCollapsed {
            expand()
        } else {
            collapse()
        }
    }

    @objc private func showVisibleIcons() {
        showItems(visible: true)
    }

    private func showItems(visible: Bool = false) {
        guard let button = toggle.button else { return }
        hiddenPanel.onSelect = { [weak self] item in
            if visible { self?.moveIcon(item, reveal: false) } else { self?.activate(item) }
        }
        hiddenPanel.onReveal = visible ? nil : { [weak self] item in self?.moveIcon(item, reveal: true) }
        do {
            let snapshot = try orderedSnapshot()
            let hidden = snapshot.hiddenIDs.union(revealedItems)
            let items = snapshot.items.filter {
                visible ? !hidden.contains($0.windowID) && !$0.isManagedBySystem : hidden.contains($0.windowID)
            }
            hiddenPanel.show(items: items, below: button, names: iconNames(snapshot.items),
                             emptyText: visible ? "No icons to move" : "No hidden icons",
                             emptyAction: items.isEmpty ? ("Settings...", { [weak self] in self?.showSettings() }) : nil)
            loadNames(snapshot.items)
        } catch HiddenItems.ScanError.screenRecordingRequired {
            hiddenPanel.show(items: [], below: button,
                             emptyText: "Allow Screen Recording for Swissroll,\nthen reopen the app to show icons.",
                             emptyAction: ("Open Settings", { [weak self] in self?.requestScreenRecording() }))
        } catch {
            hiddenPanel.show(items: [], below: button,
                             emptyText: "Could not read the menu bar.\nTry again after it has finished loading.",
                             emptyAction: ("Try Again", { [weak self] in self?.showItems(visible: visible) }))
        }
    }

    private func showMenu() {
        guard let button = toggle.button else { return }
        let menu = NSMenu()

        let settings = NSMenuItem(title: "Settings...", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())

        let autoItem = NSMenuItem(title: "Auto-hide", action: nil, keyEquivalent: "")
        let autoMenu = NSMenu()
        for seconds in Self.autoCollapseChoices {
            let item = NSMenuItem(title: seconds == 0 ? "Never" : "After \(seconds) s",
                                  action: #selector(setAutoCollapse(_:)), keyEquivalent: "")
            item.target = self
            item.tag = seconds
            item.state = seconds == autoCollapseSeconds ? .on : .off
            autoMenu.addItem(item)
        }
        autoItem.submenu = autoMenu
        menu.addItem(autoItem)

        let showAll = NSMenuItem(title: isCollapsed ? "Show original icons (Option-click)" : "Hide original icons",
                                 action: #selector(toggleExpanded), keyEquivalent: "")
        showAll.target = self
        menu.addItem(showAll)

        let hideIcon = NSMenuItem(title: "Move an icon to the hidden list…",
                                  action: #selector(showVisibleIcons), keyEquivalent: "")
        hideIcon.target = self
        menu.addItem(hideIcon)

        let permissions = NSMenuItem(title: "Allow Accessibility", action: #selector(openAccessibilitySettings), keyEquivalent: "")
        permissions.target = self
        menu.addItem(permissions)
        let recording = NSMenuItem(title: "Allow Screen Recording", action: #selector(requestScreenRecording), keyEquivalent: "")
        recording.target = self
        menu.addItem(recording)

        let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        menu.addItem(.separator())
        let help = NSMenuItem(title: "Right-click a list icon to keep it visible", action: nil, keyEquivalent: "")
        help.isEnabled = false
        menu.addItem(help)
        if let notchInfo = Self.notchInfo {
            let info = NSMenuItem(title: notchInfo, action: nil, keyEquivalent: "")
            info.isEnabled = false
            menu.addItem(info)
        }

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Swissroll", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 5), in: button)
    }

    @objc private func setAutoCollapse(_ sender: NSMenuItem) {
        autoCollapseSeconds = sender.tag
        if !isCollapsed { scheduleAutoCollapse() }
    }

    @objc private func toggleLaunchAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "Could not change Open at Login"
            alert.runModal()
        }
    }

    @objc private func openAccessibilitySettings() { requestAccessibility() }

    @objc private func requestScreenRecording() {
        if CGRequestScreenCaptureAccess() {
            if settingsWindow?.window?.isVisible == true { refreshSettings() } else { showItems() }
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Helpers

    /// Width that is free at the right of the notch, so the user knows
    /// how many icons can stay visible.
    private static var notchInfo: String? {
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }),
              let right = screen.auxiliaryTopRightArea else { return nil }
        return "Space right of the notch: \(Int(right.width)) pt"
    }

    private static let dividerImage: NSImage = {
        let image = NSImage(size: NSSize(width: 8, height: 16), flipped: false) { _ in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: NSRect(x: 3.25, y: 2, width: 1.5, height: 12),
                         xRadius: 0.75, yRadius: 0.75).fill()
            return true
        }
        image.isTemplate = true
        return image
    }()
}
