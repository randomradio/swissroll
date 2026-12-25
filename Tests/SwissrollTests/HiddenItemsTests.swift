import AppKit
import XCTest
@testable import Swissroll

final class HiddenItemsTests: XCTestCase {
    func testIconContrastUsesVisiblePixelsAndTrimsPadding() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8,
                                            bytesPerRow: 256, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        XCTAssertNil(CapturedIcon(id: 1, image: try XCTUnwrap(context.makeImage())))
        let glyph = CGRect(x: 12, y: 9, width: 18, height: 14)
        context.setFillColor(gray: 1, alpha: 0.6)
        context.fill(glyph)
        let white = try XCTUnwrap(CapturedIcon(id: 1, image: try XCTUnwrap(context.makeImage())))
        XCTAssertTrue(white.lightForeground)
        XCTAssertEqual(white.image.width, 20)
        XCTAssertEqual(white.image.height, 16)
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(glyph)
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 36, y: 9, width: 6, height: 6))
        let dark = try XCTUnwrap(CapturedIcon(id: 1, image: try XCTUnwrap(context.makeImage())))
        XCTAssertFalse(dark.lightForeground)
        XCTAssertEqual(dark.image.width, 32, "Keep the badge outside the main glyph")
    }

    func testSettingsSnapshotIncludesVisibleHiddenAndBetweenControls() throws {
        let windows = [
            window(1, name: "swissroll.divider", x: -731, width: 2016),
            window(2, name: "swissroll.toggle", x: 1325, width: 43),
            window(3, name: "Hidden", x: -771, width: 40),
            window(4, name: "Between", x: 1285, width: 40),
            window(5, name: "Clock", x: 1368, width: 144),
            window(6, name: "Different menu bar", x: 0, width: 40, y: 982)
        ]
        let snapshot = try HiddenItems.snapshot(windows: windows, hasScreenCaptureAccess: true)
        XCTAssertEqual(snapshot.items.map(\.windowID), [3, 4, 5])
        XCTAssertEqual(snapshot.hiddenIDs, [3])
        XCTAssertTrue(snapshot.items.last!.isManagedBySystem)
        XCTAssertFalse(snapshot.items[0].isManagedBySystem)
        XCTAssertThrowsError(try HiddenItems.snapshot(windows: windows, hasScreenCaptureAccess: false))
    }

    func testNamesUseKnownIdentityWithoutGuessingGenericHostNames() {
        func name(_ title: String) -> String {
            HiddenItem(windowID: 1, title: title, ownerPID: 123, frame: .zero)
                .displayName(appNames: ["com.tw93.MoleApp": "Mole"])
        }
        XCTAssertEqual(name("com.tw93.MoleApp.menuBarStatusItem"), "Mole")
        XCTAssertEqual(name("WiFi"), "Wi-Fi")
        XCTAssertEqual(name("NowPlaying"), "Now Playing")
        for title in ["", "Item-0", "statusItem", UUID().uuidString, "com.unknown.app"] {
            XCTAssertEqual(name(title), "Unnamed icon")
        }
    }

    func testNameMatchingAcceptsInsetButtonsOnlyWithinTheSameWindowAndDisplay() {
        let frame = CGRect(x: -850, y: 0, width: 38, height: 33)
        XCTAssertTrue(IconNames.framesMatch(frame, frame))
        XCTAssertFalse(IconNames.framesMatch(frame, CGRect(x: -850, y: 982, width: 38, height: 33)))
        XCTAssertFalse(IconNames.framesMatch(frame, CGRect(x: -850, y: 0, width: 90, height: 33)))
        XCTAssertFalse(IconNames.framesMatch(frame, .zero))
        XCTAssertTrue(IconNames.framesMatch(frame, CGRect(x: -845, y: 6, width: 28, height: 20)))
        XCTAssertFalse(IconNames.framesMatch(frame, CGRect(x: -820, y: 6, width: 28, height: 20)))
    }

    func testAmbiguousAccessibilityNamesAreNotAssigned() {
        let item = HiddenItem(windowID: 1, title: "Item-0", ownerPID: 123,
                              frame: CGRect(x: -850, y: 0, width: 38, height: 33))
        let button = CGRect(x: -845, y: 6, width: 28, height: 20)
        XCTAssertEqual(IconNames.match([item], candidates: [("App One", button)])[item.orderKey], "App One")
        XCTAssertTrue(IconNames.match([item], candidates: [("App One", button), ("App Two", button)]).isEmpty)
        let differentDisplay = button.offsetBy(dx: 0, dy: 982)
        XCTAssertTrue(IconNames.match([item], candidates: [("App One", differentDisplay)]).isEmpty)
    }

    func testExactRestorationRejectsHiddenButReorderedPlacement() {
        let target = CGRect(x: -850, y: 0, width: 38, height: 33)
        XCTAssertTrue(HiddenItems.adjacent(CGRect(x: -890, y: 0, width: 40, height: 33), to: target, side: .left))
        XCTAssertTrue(HiddenItems.adjacent(CGRect(x: -812, y: 0, width: 40, height: 33), to: target, side: .right))
        XCTAssertFalse(HiddenItems.adjacent(CGRect(x: -930, y: 0, width: 40, height: 33), to: target, side: .left))
        XCTAssertFalse(HiddenItems.adjacent(CGRect(x: -890, y: 982, width: 40, height: 33), to: target, side: .left))
    }

    func testMissingPermissionIsNotAnEmptyMenuBar() {
        for visible in [false, true] {
            XCTAssertThrowsError(try HiddenItems.scan(windows: [], hasScreenCaptureAccess: false,
                                                     visible: visible)) {
                XCTAssertEqual($0 as? HiddenItems.ScanError, .screenRecordingRequired)
            }
        }
    }

    func testMissingWindowListOrAnchorIsNotAnEmptyMenuBar() {
        for visible in [false, true] {
            for windows: [[String: Any]]? in [nil, [], [window(1, name: "", x: -731, width: 2016)]] {
                XCTAssertThrowsError(try HiddenItems.scan(windows: windows, hasScreenCaptureAccess: true,
                                                         visible: visible)) {
                    XCTAssertEqual($0 as? HiddenItems.ScanError, .menuBarUnavailable)
                }
            }
        }
    }

    func testHiddenIconsRemainDiscoverableOutsideTheScreen() throws {
        let windows = [
            window(1, name: "swissroll.divider", x: -731, width: 2016),
            window(2, name: "swissroll.toggle", x: 1285, width: 43),
            window(3, name: "Item-0", x: -1428, width: 40),
            window(4, name: "Battery", x: -805, width: 42),
            window(5, name: "Clock", x: 1370, width: 144),
            window(6, name: "Other display", x: -1428, width: 40, y: 982),
            window(7, name: "Panel", x: -1000, width: 40, layer: 0)
        ]
        XCTAssertEqual(try HiddenItems.scan(windows: windows, hasScreenCaptureAccess: true).map(\.windowID),
                       [3, 4])
        XCTAssertEqual(try HiddenItems.scan(windows: windows, hasScreenCaptureAccess: true,
                                           visible: true).map(\.windowID), [5])
    }

    func testValidEmptyMenuBarReturnsNoItems() throws {
        let windows = [
            window(1, name: "swissroll.divider", x: -731, width: 2016),
            window(2, name: "swissroll.toggle", x: 1285, width: 43)
        ]
        for visible in [false, true] {
            XCTAssertTrue(try HiddenItems.scan(windows: windows, hasScreenCaptureAccess: true,
                                              visible: visible).isEmpty)
        }
    }

    func testSettingsExcludeInactiveCopiesButKeepOffscreenHiddenIcons() throws {
        var copy = window(4, name: "com.example.app", x: 1300, width: 40)
        copy.removeValue(forKey: kCGWindowIsOnscreen as String)
        let windows = [
            window(1, name: "swissroll.divider", x: -759, width: 2016),
            window(2, name: "swissroll.toggle", x: 1257, width: 43),
            window(3, name: "Item-0", x: -799, width: 40), copy,
            window(5, name: "Item-0", x: 1300, width: 40),
            window(6, name: "com.randomradio.swissroll", x: 1340, width: 43),
            window(7, name: "Another copy", x: 0, width: 40)
        ]
        let snapshot = try HiddenItems.snapshot(windows: windows, hasScreenCaptureAccess: true)
        XCTAssertEqual(snapshot.hiddenIDs, [3])
        XCTAssertEqual(snapshot.items.map(\.windowID), [3, 5])
        XCTAssertEqual(try HiddenItems.scan(windows: windows, hasScreenCaptureAccess: true,
                                           visible: true).map(\.windowID), [5])
    }

    func testClickRequiresTheSelectedWindowBesideTheVisibleToggle() {
        let item = HiddenItem(windowID: 3, title: "Item-0", ownerPID: 123,
                              frame: CGRect(x: -850, y: 0, width: 38, height: 33))
        let toggle = window(1, name: "swissroll.toggle", x: 1257, width: 43)
        let neighbor = window(2, name: "Item-0", x: 1300, width: 38)
        let current = window(3, name: "Item-0", x: 1300, width: 38)
        XCTAssertEqual(HiddenItems.clickTarget(item, in: [toggle, current])?.frame.minX, 1300)
        let left = window(3, name: "Item-0", x: 1219, width: 38)
        XCTAssertEqual(HiddenItems.clickTarget(item, in: [toggle, left])?.frame.minX, 1219)
        let overlap = window(3, name: "Item-0", x: 1228, width: 38)
        XCTAssertNil(HiddenItems.clickTarget(item, in: [toggle, overlap]))
        let displaced = window(3, name: "Item-0", x: 1338, width: 38)
        XCTAssertNil(HiddenItems.clickTarget(item, in: [toggle, neighbor, displaced]))
        XCTAssertNil(HiddenItems.clickTarget(item, in: [toggle, neighbor]))
        XCTAssertNil(HiddenItems.clickTarget(item, in: [toggle, window(3, name: "Item-0", x: 1300, width: 38, y: 982)]))
        var replaced = current
        replaced[kCGWindowOwnerPID as String] = 321
        XCTAssertNil(HiddenItems.clickTarget(item, in: [toggle, replaced]))
        var invisible = current
        invisible.removeValue(forKey: kCGWindowIsOnscreen as String)
        XCTAssertNil(HiddenItems.clickTarget(item, in: [toggle, invisible]))
        var hiddenToggle = toggle
        hiddenToggle[kCGWindowIsOnscreen as String] = false
        XCTAssertNil(HiddenItems.clickTarget(item, in: [hiddenToggle, left]))
    }

    func testInterfaceDiscoveryIncludesPopoversButNotMenuBarOrOwnPanel() {
        var popover = window(10, name: "Popover", x: 1050, width: 300, y: 38, layer: 101)
        popover[kCGWindowBounds as String] = ["X": 1050, "Y": 38, "Width": 300, "Height": 450]
        var ownPanel = popover
        ownPanel[kCGWindowNumber as String] = 11
        ownPanel[kCGWindowOwnerPID as String] = Int(getpid())
        var desktop = popover
        desktop[kCGWindowNumber as String] = 12
        desktop[kCGWindowLayer as String] = -1
        let windows = HiddenItems.interfaceWindows(in: [popover, ownPanel, desktop,
            window(13, name: "Icon", x: 1290, width: 38)])
        XCTAssertEqual(Set(windows.keys), [10])
        let icon = CGRect(x: 1290, y: 0, width: 38, height: 33)
        XCTAssertTrue(HiddenItems.isInterface(windows[10]!, near: icon))
        XCTAssertFalse(HiddenItems.isInterface(CGRect(x: 20, y: 38, width: 300, height: 450), near: icon))
        XCTAssertFalse(HiddenItems.isInterface(CGRect(x: 1050, y: 982, width: 300, height: 450), near: icon))
    }

    private func window(_ id: Int, name: String, x: CGFloat, width: CGFloat,
                        y: CGFloat = 0, layer: Int = 25) -> [String: Any] {
        [
            kCGWindowNumber as String: id,
            kCGWindowIsOnscreen as String: x >= 0,
            kCGWindowOwnerPID as String: 123,
            kCGWindowName as String: name,
            kCGWindowLayer as String: layer,
            kCGWindowBounds as String: ["X": x, "Y": y, "Width": width, "Height": CGFloat(33)]
        ]
    }
}
