import AppKit
import ApplicationServices

// CGImage is immutable; the panel creates NSImage only after returning to the main actor.
struct CapturedIcon: @unchecked Sendable {
    let id: CGWindowID
    let image: CGImage
    let lightForeground: Bool

    // Status windows include menu bar padding and a faint shadow. Measure the
    // artwork once on the capture worker, keeping original colors and badges.
    init?(id: CGWindowID, image: CGImage) {
        let width = image.width, height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        defer { withExtendedLifetime(context) {} }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var left = width, top = height, right = -1, bottom = -1
        var brightness = 0, opacity = 0
        for y in 0..<height {
            for x in 0..<width {
                let p = pixels + (y * width + x) * 4
                let alpha = Int(p[3])
                guard alpha >= 48 else { continue }
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = max(bottom, y)
                brightness += 3 * Int(p[0]) + 6 * Int(p[1]) + Int(p[2])
                opacity += alpha
            }
        }
        guard opacity > 0 else { return nil }
        let bounds = CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
        self.id = id
        self.image = image.cropping(to: bounds.insetBy(dx: -1, dy: -1)) ?? image
        lightForeground = brightness >= 5 * opacity
    }

    @MainActor
    func displayImage() -> NSImage {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let scale = min(40 / width, 21 / height)
        let icon = NSImage(cgImage: image, size: NSSize(width: width * scale, height: height * scale))
        let size = NSSize(width: max(32, ceil(icon.size.width) + 6), height: 30)
        let background = NSColor(white: lightForeground ? 0.16 : 0.96, alpha: 1)
        return NSImage(size: size, flipped: false) { rect in
            background.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
            icon.draw(at: NSPoint(x: rect.midX - icon.size.width / 2, y: rect.midY - icon.size.height / 2),
                      from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
    }
}

struct HiddenItem: Sendable {
    let windowID: CGWindowID
    let title: String
    let ownerPID: pid_t
    let frame: CGRect

    var orderKey: String { "\(ownerPID):\(windowID)" }

    var isManagedBySystem: Bool {
        title == "Clock" || title.hasPrefix("BentoBox") || title == "AudioVideoModule"
    }

    func displayName(appNames: [String: String]) -> String {
        let systemNames = ["WiFi": "Wi-Fi", "NowPlaying": "Now Playing", "Battery": "Battery",
                           "Clock": "Date & Time", "BentoBox-0": "Control Center",
                           "AudioVideoModule": "Privacy Indicator", "codexbar-merged": "CodexBar",
                           "FocusModes": "Focus", "ScreenMirroring": "Screen Mirroring",
                           "raycastIcon": "Raycast", "alma": "Alma",
                           "AccessibilityShortcuts": "Accessibility Shortcuts",
                           "KeyboardBrightness": "Keyboard Brightness", "UserSwitcher": "Fast User Switching"]
        if let name = systemNames[title] { return name }
        if let bundle = appNames.keys.sorted(by: { $0.count > $1.count }).first(where: {
            title == $0 || title.hasPrefix($0 + ".")
        }) { return appNames[bundle]! }
        if !title.isEmpty, !title.hasPrefix("Item-"), title != "statusItem",
           UUID(uuidString: title) == nil, !title.contains(".") { return title }
        return "Unnamed icon"
    }
}

struct MenuBarSnapshot {
    let items: [HiddenItem]
    let hiddenIDs: Set<CGWindowID>
}

enum HiddenItems {
    enum ScanError: Error {
        case screenRecordingRequired
        case menuBarUnavailable
    }

    static func snapshot() throws -> MenuBarSnapshot {
        let allowed = CGPreflightScreenCaptureAccess()
        let windows = allowed ? CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] : nil
        return try snapshot(windows: windows, hasScreenCaptureAccess: allowed)
    }

    static func snapshot(windows: [[String: Any]]?, hasScreenCaptureAccess: Bool) throws -> MenuBarSnapshot {
        guard hasScreenCaptureAccess else { throw ScanError.screenRecordingRequired }
        guard let windows, let divider = ownItem("swissroll.divider", in: windows) else {
            throw ScanError.menuBarUnavailable
        }
        // Control Center also keeps inactive copies at old menu bar positions.
        // Hidden windows are offscreen by design. Only the visible side needs this check.
        let visible = onScreenIDs(in: windows)
        let all = items(in: windows, dividerX: .infinity, menuBarY: divider.frame.minY)
        let hidden = Set(all.filter { $0.frame.maxX <= divider.frame.minX + 1 }.map(\.windowID))
        let active = all.filter {
            hidden.contains($0.windowID) || ($0.frame.minX >= divider.frame.maxX - 1 && visible.contains($0.windowID))
        }
        return MenuBarSnapshot(items: active, hiddenIDs: hidden)
    }

    private static func onScreenIDs(in windows: [[String: Any]]) -> Set<CGWindowID> {
        Set(windows.compactMap { info in
            guard info[kCGWindowIsOnscreen as String] as? Bool == true,
                  let id = info[kCGWindowNumber as String] as? Int else { return nil }
            return CGWindowID(id)
        })
    }

    // WindowServer uses top-left coordinates for these status item bounds.
    static func scan(visible: Bool = false) throws -> [HiddenItem] {
        let hasScreenCaptureAccess = CGPreflightScreenCaptureAccess()
        let windows = hasScreenCaptureAccess
            ? CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]]
            : nil
        return try scan(windows: windows, hasScreenCaptureAccess: hasScreenCaptureAccess, visible: visible)
    }

    static func scan(windows: [[String: Any]]?, hasScreenCaptureAccess: Bool,
                     visible: Bool = false) throws -> [HiddenItem] {
        // Without consent macOS omits the hosted divider's name, not just icon images.
        guard hasScreenCaptureAccess else { throw ScanError.screenRecordingRequired }
        guard let windows,
              let anchor = ownItem(visible ? "swissroll.toggle" : "swissroll.divider", in: windows) else {
            throw ScanError.menuBarUnavailable
        }
        let candidates = items(in: windows, dividerX: visible ? .infinity : anchor.frame.minX,
                               menuBarY: anchor.frame.minY)
        guard visible else { return candidates }
        let active = onScreenIDs(in: windows)
        return candidates.filter { $0.frame.minX >= anchor.frame.maxX - 1 && active.contains($0.windowID) }
    }

    static func find(_ id: CGWindowID) -> HiddenItem? {
        let windows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
        return items(in: windows, dividerX: .infinity, menuBarY: nil)
            .first { $0.windowID == id }
    }

    static func ownItem(_ title: String) -> HiddenItem? {
        let windows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
        return ownItem(title, in: windows)
    }

    private static func ownItem(_ title: String, in windows: [[String: Any]]) -> HiddenItem? {
        guard let info = windows.first(where: {
            ($0[kCGWindowLayer as String] as? Int) == 25 && ($0[kCGWindowName as String] as? String) == title
        }), let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
              let x = bounds["X"], let y = bounds["Y"],
              let width = bounds["Width"], let height = bounds["Height"],
              let number = info[kCGWindowNumber as String] as? Int,
              let pid = info[kCGWindowOwnerPID as String] as? Int else { return nil }
        return HiddenItem(windowID: CGWindowID(number), title: title, ownerPID: pid_t(pid),
                          frame: CGRect(x: x, y: y, width: width, height: height))
    }

    private static func items(in windows: [[String: Any]], dividerX: CGFloat, menuBarY: CGFloat?) -> [HiddenItem] {
        return windows.compactMap { info -> HiddenItem? in
            guard (info[kCGWindowLayer as String] as? Int) == 25,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"],
                  let width = bounds["Width"], let height = bounds["Height"],
                  width >= 8, width <= 160, height >= 16, height <= 40,
                  (menuBarY == nil || abs(y - menuBarY!) <= 3), x + width <= dividerX + 1,
                  let number = info[kCGWindowNumber as String] as? Int,
                  let pid = info[kCGWindowOwnerPID as String] as? Int else { return nil }
            let title = (info[kCGWindowName as String] as? String) ?? ""
            guard title != "swissroll.toggle", title != "swissroll.divider",
                  title != "com.randomradio.swissroll" else { return nil }
            return HiddenItem(windowID: CGWindowID(number), title: title,
                              ownerPID: pid_t(pid),
                              frame: CGRect(x: x, y: y, width: width, height: height))
        }.sorted { $0.frame.minX < $1.frame.minX }
    }

    nonisolated static func capture(_ id: CGWindowID) -> CapturedIcon? {
        var pointers = [UnsafeRawPointer(bitPattern: UInt(id))]
        guard let windows = pointers.withUnsafeMutableBufferPointer({
            CFArrayCreate(kCFAllocatorDefault, $0.baseAddress, $0.count, nil)
        }), let image = SwissrollWindowImage(.null, windows, [.boundsIgnoreFraming, .bestResolution])?
            .takeRetainedValue() else { return nil }
        return CapturedIcon(id: id, image: image)
    }

    static func clickTarget(_ item: HiddenItem, in windows: [[String: Any]]) -> HiddenItem? {
        let active = onScreenIDs(in: windows)
        guard let toggle = ownItem("swissroll.toggle", in: windows),
              active.contains(toggle.windowID), active.contains(item.windowID),
              let current = items(in: windows, dividerX: .infinity, menuBarY: toggle.frame.minY)
                .first(where: { $0.orderKey == item.orderKey && $0.title == item.title }),
              besideToggle(current.frame, toggle.frame) else { return nil }
        return current
    }

    static func click(_ item: HiddenItem) async -> HiddenItem? {
        let originalPointer = CGEvent(source: nil)?.location
        guard AXIsProcessTrusted(), !Task.isCancelled, !mouseDown,
              let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]],
              let current = clickTarget(item, in: windows),
              let screen = screen(containing: current.frame.midpoint),
              let display = displayBounds(screen), display.contains(current.frame),
              current.frame.minX >= (screen.auxiliaryTopRightArea?.minX ?? display.minX),
              let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown,
                                 mouseCursorPosition: current.frame.midpoint, mouseButton: .left),
              let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp,
                               mouseCursorPosition: current.frame.midpoint, mouseButton: .left) else { return nil }
        // macOS-hosted items often expose no AXPress action. Send a normal click
        // only after the exact window has been moved into the visible section.
        for event in [down, up] {
            event.flags = []
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(current.windowID))
            event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent,
                                       value: Int64(current.windowID))
        }
        down.post(tap: .cgSessionEventTap)
        try? await Task.sleep(for: .milliseconds(30))
        up.post(tap: .cgSessionEventTap)
        if let originalPointer, let pointer = CGEvent(source: nil)?.location,
           abs(pointer.x - current.frame.midX) < 1, abs(pointer.y - current.frame.midY) < 1 {
            CGWarpMouseCursorPosition(originalPointer)
        }
        return current
    }

    static func isVisible(_ item: HiddenItem) -> Bool {
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { ($0[kCGWindowNumber as String] as? Int) == Int(item.windowID) }
    }

    static func visibleInterfaceWindows() -> [CGWindowID: CGRect] {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                kCGNullWindowID) as? [[String: Any]] ?? []
        return interfaceWindows(in: windows)
    }

    static func interfaceWindows(in windows: [[String: Any]]) -> [CGWindowID: CGRect] {
        var result: [CGWindowID: CGRect] = [:]
        for info in windows {
            guard let id = info[kCGWindowNumber as String] as? Int,
                  let pid = info[kCGWindowOwnerPID as String] as? Int, pid != getpid(),
                  let layer = info[kCGWindowLayer as String] as? Int, layer >= 0,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.width > 40, frame.height > 40 else { continue }
            result[CGWindowID(id)] = frame
        }
        return result
    }

    static func isInterface(_ frame: CGRect, near item: CGRect) -> Bool {
        frame.minY >= item.minY && frame.minY <= item.maxY + 80
            && frame.maxX >= item.minX - 40 && frame.minX <= item.maxX + 40
    }

    static var mouseDown: Bool {
        CGEventSource.buttonState(.combinedSessionState, button: .left)
            || CGEventSource.buttonState(.combinedSessionState, button: .right)
    }

    enum MoveSide { case left, right }

    static func adjacent(_ item: CGRect, to target: CGRect, side: MoveSide) -> Bool {
        guard abs(item.midY - target.midY) <= 3 else { return false }
        return abs(side == .left ? item.maxX - target.minX : item.minX - target.maxX) <= 1
    }

    // Control Center can place a system icon on the opposite side of the toggle.
    static func besideToggle(_ item: CGRect, _ toggle: CGRect) -> Bool {
        adjacent(item, to: toggle, side: .right) || adjacent(item, to: toggle, side: .left)
    }

    static func moveAdjacent(_ item: HiddenItem, to target: HiddenItem, side: MoveSide) async -> Bool {
        guard AXIsProcessTrusted() else { return false }
        var previousPlacement: CGRect?
        // Re-read both ends together. A new status item can shift the whole bar during a move.
        for step in 0...24 {
            guard !Task.isCancelled, !mouseDown,
                  let windows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]],
                  let toggle = ownItem("swissroll.toggle", in: windows) else { return false }
            let visible = onScreenIDs(in: windows)
            guard visible.contains(toggle.windowID) else { return false }
            let bar = items(in: windows, dividerX: .infinity, menuBarY: toggle.frame.minY)
            guard let source = bar.first(where: { $0.orderKey == item.orderKey && $0.title == item.title }),
                  let anchor = bar.first(where: { $0.orderKey == target.orderKey })
                    ?? ownItem(target.title, in: windows),
                  anchor.orderKey == target.orderKey, anchor.title == target.title,
                  abs(source.frame.midY - anchor.frame.midY) <= 3 else { return false }
            let placed = anchor.windowID == toggle.windowID
                ? visible.contains(source.windowID) && besideToggle(source.frame, toggle.frame)
                : adjacent(source.frame, to: anchor.frame, side: side)
            if placed && (step == 0 || previousPlacement == source.frame) { return true }
            previousPlacement = placed ? source.frame : nil
            if !placed && (step == 0 || (step == 10 && source.frame == item.frame)) {
                guard await drag(source, to: anchor, side: side) else { return false }
            }
            try? await Task.sleep(for: .milliseconds(40))
        }
        return false
    }

    private static func drag(_ item: HiddenItem, to target: HiddenItem, side: MoveSide) async -> Bool {
        let pointer = CGEvent(source: nil)?.location
        let edge = side == .left ? target.frame.minX : target.frame.maxX
        let movingRight = item.frame.minX < target.frame.minX
        let start = CGPoint(x: edge + (movingRight ? 0 : side == .left ? -1 : 1), y: target.frame.midY)
        let end = CGPoint(x: edge - (movingRight ? item.frame.width : 0), y: target.frame.midY)
        return await Task.detached(priority: .userInitiated) {
            guard !mouseDown, let source = CGEventSource(stateID: .hidSystemState) else { return false }
            func event(_ type: CGEventType, point: CGPoint, window: CGWindowID) -> CGEvent? {
                guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                          mouseCursorPosition: point, mouseButton: .left) else { return nil }
                event.flags = type == .leftMouseDown ? .maskCommand : []
                for field in [CGEventField.mouseEventWindowUnderMousePointer,
                              .mouseEventWindowUnderMousePointerThatCanHandleThisEvent,
                              CGEventField(rawValue: 0x33)!] {
                    event.setIntegerValueField(field, value: Int64(window))
                }
                return event
            }
            guard let down = event(.leftMouseDown, point: start, window: item.windowID),
                  let up = event(.leftMouseUp, point: end, window: target.windowID) else { return false }
            // These are window-relative placement coordinates, including hidden
            // windows. Clamping the edge would select a different insertion slot.
            down.post(tap: .cgSessionEventTap)
            usleep(80_000)
            up.post(tap: .cgSessionEventTap)
            usleep(80_000)
            if let pointer, let location = CGEvent(source: nil)?.location,
               abs(location.x - end.x) <= 1, abs(location.y - end.y) <= 1 {
                CGWarpMouseCursorPosition(pointer)
            }
            return true
        }.value
    }

    private static func displayBounds(_ screen: NSScreen) -> CGRect? {
        guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return CGDisplayBounds(id.uint32Value)
    }

    private static func screen(containing point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { displayBounds($0)?.contains(point) == true }
    }
}

private extension CGRect {
    var midpoint: CGPoint { CGPoint(x: midX, y: midY) }
}

// The SDK removed the Swift declaration in macOS 15, but the WindowServer
// entry point still captures individual offscreen status windows.
@_silgen_name("CGWindowListCreateImageFromArray")
private func SwissrollWindowImage(
    _ bounds: CGRect, _ windows: CFArray, _ options: CGWindowImageOption
) -> Unmanaged<CGImage>?
