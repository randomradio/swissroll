import AppKit

@MainActor
final class IconSettingsWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private let table = NSTableView()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let permissions = NSTextField(labelWithString: "")
    private let accessibility = NSButton(title: "Accessibility Settings", target: nil, action: nil)
    private let recording = NSButton(title: "Screen Recording Settings", target: nil, action: nil)
    private let refresh = NSButton(title: "Refresh", target: nil, action: nil)
    private var items: [HiddenItem] = []
    private var hiddenIDs: Set<CGWindowID> = []
    private var names: [CGWindowID: String] = [:]
    private var images: [CGWindowID: NSImage] = [:]
    private var captureTask: Task<Void, Never>?
    private var worker: Task<[CapturedIcon], Never>?
    private var canEdit = false
    private var busy = false

    var onRefresh: (() -> Void)?
    var onChange: ((HiddenItem, Bool) -> Void)?
    var onAccessibility: (() -> Void)?
    var onScreenRecording: (() -> Void)?

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 600),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "Swissroll Settings"
        window.minSize = NSSize(width: 540, height: 400)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        guard let content = window.contentView else { return }

        let title = NSTextField(labelWithString: "Menu Bar Icons")
        title.font = .systemFont(ofSize: 22, weight: .semibold)
        title.frame = NSRect(x: 24, y: 552, width: 520, height: 28)
        title.autoresizingMask = [.width, .minYMargin]
        content.addSubview(title)
        let detail = NSTextField(labelWithString: "Select Hide to keep an icon in Swissroll. Changes apply immediately.")
        detail.textColor = .secondaryLabelColor
        detail.font = .systemFont(ofSize: 12)
        detail.frame = NSRect(x: 24, y: 527, width: 532, height: 20)
        detail.autoresizingMask = [.width, .minYMargin]
        content.addSubview(detail)

        permissions.frame = NSRect(x: 24, y: 498, width: 532, height: 20)
        permissions.font = .systemFont(ofSize: 11)
        permissions.autoresizingMask = [.width, .minYMargin]
        content.addSubview(permissions)
        for (button, x, width, action) in [
            (accessibility, CGFloat(20), CGFloat(190), #selector(requestAccessibility)),
            (recording, CGFloat(214), CGFloat(218), #selector(requestRecording))
        ] {
            button.frame = NSRect(x: x, y: 461, width: width, height: 30)
            button.autoresizingMask = [.minYMargin]
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
            content.addSubview(button)
        }

        let nameColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("icon"))
        nameColumn.title = "Icon"
        nameColumn.width = 400
        nameColumn.minWidth = 280
        let hiddenColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("hidden"))
        hiddenColumn.title = "Hide"
        hiddenColumn.width = 84
        hiddenColumn.minWidth = 84
        hiddenColumn.maxWidth = 84
        table.addTableColumn(nameColumn)
        table.addTableColumn(hiddenColumn)
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.rowHeight = 48
        table.usesAlternatingRowBackgroundColors = true
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Menu bar icon visibility")
        let scroll = NSScrollView(frame: NSRect(x: 24, y: 88, width: 532, height: 361))
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.documentView = table
        content.addSubview(scroll)

        status.frame = NSRect(x: 24, y: 22, width: 424, height: 54)
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.autoresizingMask = [.width]
        content.addSubview(status)
        refresh.frame = NSRect(x: 460, y: 28, width: 96, height: 30)
        refresh.autoresizingMask = [.minXMargin]
        refresh.bezelStyle = .rounded
        refresh.target = self
        refresh.action = #selector(refreshItems)
        content.addSubview(refresh)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show() {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func update(items: [HiddenItem], hiddenIDs: Set<CGWindowID>, names: [CGWindowID: String],
                accessibilityAllowed: Bool, recordingAllowed: Bool, message: String? = nil) {
        self.items = items
        self.hiddenIDs = hiddenIDs
        self.names = names
        canEdit = accessibilityAllowed && recordingAllowed
        permissions.stringValue = "Accessibility: \(accessibilityAllowed ? "Allowed" : "Needed")  |  Screen Recording: \(recordingAllowed ? "Allowed" : "Needed")"
        accessibility.isEnabled = !accessibilityAllowed
        recording.isEnabled = !recordingAllowed
        status.stringValue = message ?? "\(hiddenIDs.count) hidden of \(items.count) icons. System-managed icons cannot be moved.\nSome apps do not provide an icon name. Use the icon image to identify them."
        images = images.filter { id, _ in items.contains { $0.windowID == id } }
        table.reloadData()
        captureTask?.cancel()
        worker?.cancel()
        guard recordingAllowed, window?.isVisible == true else { return }
        let ids = items.map(\.windowID)
        let task = Task.detached(priority: .userInitiated) {
            ids.compactMap { Task.isCancelled ? nil : HiddenItems.capture($0) }
        }
        worker = task
        captureTask = Task { [weak self] in
            let captures = await task.value
            guard !Task.isCancelled, let self else { return }
            for capture in captures {
                images[capture.id] = capture.displayImage()
            }
            table.reloadData()
            worker = nil
        }
    }

    func setBusy(_ value: Bool) {
        busy = value
        refresh.isEnabled = !value
        if value { status.stringValue = "Moving icon..." }
        table.reloadData()
    }

    func updateNames(_ names: [CGWindowID: String]) {
        self.names = names
        table.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = items[row]
        let name = names[item.windowID] ?? "Unnamed icon"
        if tableColumn?.identifier.rawValue == "hidden" {
            let checkbox = NSButton(checkboxWithTitle: "", target: self, action: #selector(changeHidden(_:)))
            checkbox.tag = row
            checkbox.state = hiddenIDs.contains(item.windowID) ? .on : .off
            checkbox.isEnabled = canEdit && !busy && !item.isManagedBySystem
            checkbox.setAccessibilityLabel("Hide \(name)")
            checkbox.toolTip = item.isManagedBySystem ? "Managed by macOS" : "Hide this icon with Swissroll"
            return checkbox
        }
        let cell = NSTableCellView(frame: NSRect(x: 0, y: 0, width: tableColumn?.width ?? 400, height: 48))
        let icon = NSImageView(frame: NSRect(x: 6, y: 9, width: 46, height: 30))
        icon.image = images[item.windowID] ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil)
        icon.imageScaling = .scaleProportionallyDown
        cell.addSubview(icon)
        let label = NSTextField(labelWithString: name)
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.frame = NSRect(x: 62, y: 23, width: cell.bounds.width - 72, height: 19)
        label.autoresizingMask = [.width]
        cell.addSubview(label)
        cell.textField = label
        let detail = NSTextField(labelWithString: item.isManagedBySystem ? "Managed by macOS" :
            (hiddenIDs.contains(item.windowID) ? "In Swissroll" : "In menu bar"))
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.frame = NSRect(x: 62, y: 6, width: cell.bounds.width - 72, height: 16)
        detail.autoresizingMask = [.width]
        cell.addSubview(detail)
        return cell
    }

    @objc private func changeHidden(_ sender: NSButton) {
        guard items.indices.contains(sender.tag) else { return }
        let item = items[sender.tag]
        let hidden = sender.state == .on
        sender.state = hiddenIDs.contains(item.windowID) ? .on : .off
        onChange?(item, hidden)
    }

    @objc private func refreshItems() { onRefresh?() }
    @objc private func requestAccessibility() { onAccessibility?() }
    @objc private func requestRecording() { onScreenRecording?() }
    func windowDidBecomeKey(_ notification: Notification) { onRefresh?() }
    func windowWillClose(_ notification: Notification) {
        captureTask?.cancel()
        worker?.cancel()
    }
}
