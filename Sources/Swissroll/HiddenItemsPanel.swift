import AppKit

@MainActor
final class HiddenItemsPanel: NSObject {
    private let panel = IconPanel(
        contentRect: NSRect(x: 0, y: 0, width: 300, height: 52),
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: false
    )
    private var monitor: Any?
    private var items: [HiddenItem] = []
    private var imageTask: Task<Void, Never>?
    private var captureWorker: Task<[CapturedIcon], Never>?
    private var images: [CGWindowID: NSImage] = [:]
    private var buttons: [CGWindowID: NSButton] = [:]
    private var emptyAction: (() -> Void)?
    private var selectedIndex = 0
    var onSelect: ((HiddenItem) -> Void)?
    var onReveal: ((HiddenItem) -> Void)?
    var onSettings: (() -> Void)?

    override init() {
        super.init()
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.transient, .moveToActiveSpace]
        panel.onKey = { [weak self] in self?.handleKey($0) ?? false }
        panel.onDismiss = { [weak self] in self?.hide() }
    }

    var isVisible: Bool { panel.isVisible }

    func show(items: [HiddenItem], below button: NSStatusBarButton, names: [CGWindowID: String] = [:],
              emptyText: String = "No hidden icons",
              emptyAction: (title: String, perform: () -> Void)? = nil) {
        hide()
        self.items = items
        self.emptyAction = emptyAction?.perform
        let currentIDs = Set(items.map(\.windowID))
        images = images.filter { currentIDs.contains($0.key) }
        buttons.removeAll()
        selectedIndex = 0
        guard let screen = button.window?.screen ?? NSScreen.main else { return }
        let frame = button.window?.frame ?? screen.frame
        let top = min(frame.minY - 6, screen.visibleFrame.maxY - 6)
        let hasAction = items.isEmpty && emptyAction != nil
        let width = min(items.isEmpty ? (hasAction ? 320 : 230) : 292, screen.visibleFrame.width)
        let contentHeight = CGFloat(items.count) * 38
        let desiredHeight: CGFloat = items.isEmpty ? (hasAction ? 102 : 54) : min(contentHeight + 58, 480)
        let height = min(desiredHeight, max(54, top - screen.visibleFrame.minY - 8))
        let background = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        background.material = .popover
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 11
        background.layer?.masksToBounds = true

        if items.isEmpty {
            let label = NSTextField(wrappingLabelWithString: emptyText)
            label.frame = NSRect(x: 12, y: hasAction ? 48 : 16,
                                width: width - 24, height: hasAction ? 40 : 20)
            label.alignment = .center
            label.font = .systemFont(ofSize: 12)
            background.addSubview(label)
            if let emptyAction {
                let action = NSButton(title: emptyAction.title, target: self,
                                      action: #selector(performEmptyAction))
                action.bezelStyle = .rounded
                action.frame = NSRect(x: (width - 180) / 2, y: 12, width: 180, height: 28)
                background.addSubview(action)
            }
        } else {
            let heading = NSTextField(labelWithString: "Menu Bar Icons")
            heading.font = .systemFont(ofSize: 14, weight: .bold)
            heading.frame = NSRect(x: 16, y: height - 34, width: 150, height: 22)
            background.addSubview(heading)
            let settings = NSButton(title: "Settings...", target: self, action: #selector(openSettings))
            settings.bezelStyle = .inline
            settings.font = .systemFont(ofSize: 13, weight: .semibold)
            settings.frame = NSRect(x: width - 98, y: height - 35, width: 84, height: 24)
            background.addSubview(settings)
            let scroll = NSScrollView(frame: NSRect(x: 8, y: 8, width: width - 16, height: height - 50))
            scroll.drawsBackground = false
            scroll.scrollerStyle = .overlay
            scroll.hasVerticalScroller = contentHeight > scroll.contentSize.height
            scroll.autohidesScrollers = true
            scroll.hasHorizontalScroller = false
            scroll.horizontalScrollElasticity = .none
            scroll.verticalScrollElasticity = .automatic
            let content = IconColumnView(frame: NSRect(x: 0, y: 0, width: scroll.contentSize.width,
                                                       height: contentHeight))
            for (index, item) in items.enumerated() {
                let button = IconRowButton(frame: NSRect(x: 4, y: CGFloat(index) * 38,
                                                    width: content.bounds.width - 8, height: 38))
                button.bezelStyle = .regularSquare
                button.isBordered = false
                button.focusRingType = .none
                button.title = names[item.windowID] ?? "Unnamed icon \(index + 1)"
                button.onKey = { [weak self] in self?.handleKey($0) ?? false }
                button.onFocus = { [weak self] in self?.selectRow(index) }
                button.tag = index
                button.target = self
                button.action = #selector(selectItem(_:))
                button.toolTip = button.title
                button.setAccessibilityLabel(button.toolTip)
                button.image = images[item.windowID]
                    ?? NSImage(systemSymbolName: "app", accessibilityDescription: button.toolTip)
                button.imageScaling = .scaleProportionallyDown
                if onReveal != nil && !item.isManagedBySystem {
                    let menu = NSMenu()
                    let reveal = NSMenuItem(title: "Show in Menu Bar", action: #selector(revealItem(_:)), keyEquivalent: "")
                    reveal.target = self
                    reveal.tag = index
                    menu.addItem(reveal)
                    button.menu = menu
                }
                content.addSubview(button)
                buttons[item.windowID] = button
            }
            scroll.documentView = content
            background.addSubview(scroll)
        }
        panel.contentView = background
        let x = max(screen.visibleFrame.minX, min(frame.midX - width / 2, screen.visibleFrame.maxX - width))
        panel.setFrame(NSRect(x: x, y: top - height, width: width, height: height), display: true)
        panel.makeKeyAndOrderFront(nil)
        if let first = items.first, let row = buttons[first.windowID] {
            panel.makeFirstResponder(row)
        }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.hide()
        }
        if !items.isEmpty && CGPreflightScreenCaptureAccess() {
            let ids = items.map(\.windowID)
            captureWorker = Task.detached(priority: .userInitiated) {
                ids.compactMap { id -> CapturedIcon? in
                    guard !Task.isCancelled else { return nil }
                    return HiddenItems.capture(id)
                }
            }
            imageTask = Task { [weak self] in
                guard let captures = await self?.captureWorker?.value else { return }
                guard let self, self.panel.isVisible, !Task.isCancelled else { return }
                self.captureWorker = nil
                for capture in captures {
                    let image = capture.displayImage()
                    self.images[capture.id] = image
                    self.buttons[capture.id]?.image = image
                }
            }
        }
    }

    func hide() {
        emptyAction = nil
        imageTask?.cancel()
        imageTask = nil
        captureWorker?.cancel()
        captureWorker = nil
        panel.orderOut(nil)
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    func updateNames(_ names: [CGWindowID: String]) {
        for (id, button) in buttons {
            guard let name = names[id] else { continue }
            button.title = name
            button.toolTip = name
            button.setAccessibilityLabel(name)
            button.needsDisplay = true
        }
    }

    @objc private func performEmptyAction() {
        let action = emptyAction
        hide()
        action?()
    }

    @objc private func selectItem(_ sender: NSButton) {
        guard items.indices.contains(sender.tag) else { return }
        let item = items[sender.tag]
        hide()
        onSelect?(item)
    }

    @objc private func revealItem(_ sender: NSMenuItem) {
        guard items.indices.contains(sender.tag) else { return }
        let item = items[sender.tag]
        hide()
        onReveal?(item)
    }

    @objc private func openSettings() {
        hide()
        onSettings?()
    }

    private func selectRow(_ index: Int) {
        selectedIndex = index
        for (offset, item) in items.enumerated() {
            (buttons[item.windowID] as? IconRowButton)?.isSelected = offset == index
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        if event.keyCode == 53 { hide(); return true }
        if event.keyCode == 36 || event.keyCode == 76,
           let button = panel.firstResponder as? NSButton, !(button is IconRowButton) {
            button.performClick(nil)
            return true
        }
        guard !items.isEmpty else { return false }
        if event.keyCode == 125 || event.keyCode == 126 {
            let index = min(max(selectedIndex + (event.keyCode == 125 ? 1 : -1), 0), items.count - 1)
            selectRow(index)
            if let row = buttons[items[index].windowID] {
                panel.makeFirstResponder(row)
                row.scrollToVisible(row.bounds)
            }
            return true
        }
        if event.keyCode == 36 || event.keyCode == 76 {
            if let row = buttons[items[selectedIndex].windowID] { selectItem(row) }
            return true
        }
        return false
    }
}

private final class IconPanel: NSPanel {
    var onKey: ((NSEvent) -> Bool)?
    var onDismiss: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }
    override func cancelOperation(_ sender: Any?) { onDismiss?() }
    override func resignKey() {
        super.resignKey()
        onDismiss?()
    }
}

private final class IconRowButton: NSButton {
    var onKey: ((NSEvent) -> Bool)?
    var onFocus: (() -> Void)?
    var isSelected = false { didSet { needsDisplay = true } }
    private var hoverArea: NSTrackingArea?

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool {
        onFocus?()
        return true
    }
    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }
    override func updateTrackingAreas() {
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { needsDisplay = true }
    override func mouseExited(with event: NSEvent) { needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        let selected = isSelected || isHighlighted
        let hovered = window.map { bounds.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } ?? false
        if selected || hovered {
            (selected ? NSColor.selectedContentBackgroundColor : NSColor.quaternaryLabelColor).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 2), xRadius: 6, yRadius: 6).fill()
        }
        if let image {
            let origin = NSPoint(x: 29 - image.size.width / 2, y: (bounds.height - image.size.height) / 2)
            image.draw(in: NSRect(origin: origin, size: image.size), from: .zero,
                       operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let ink: NSColor = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .white : .black
        (title as NSString).draw(in: NSRect(x: 62, y: 9, width: bounds.width - 72, height: 20),
                                withAttributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold),
                                                 .foregroundColor: selected ? NSColor.alternateSelectedControlTextColor : ink,
                                                 .paragraphStyle: paragraph])
    }
}

private final class IconColumnView: NSView {
    override var isFlipped: Bool { true }
}
