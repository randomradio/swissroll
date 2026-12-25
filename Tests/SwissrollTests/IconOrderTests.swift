import XCTest
@testable import Swissroll

final class IconOrderTests: XCTestCase {
    func testActivationMovesDoNotReorderTheListAndOrderSurvivesAppRelaunch() {
        let suite = "SwissrollTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let order = IconOrder(defaults: defaults)
        order.update([item(1), item(2), item(3)])
        order.update([item(2), item(3), item(1)])
        XCTAssertEqual(order.sorted([item(2), item(3), item(1)]).map(\.windowID), [1, 2, 3])
        let reopened = IconOrder(defaults: defaults)
        XCTAssertEqual(reopened.sorted([item(3), item(1)]).map(\.windowID), [1, 3])
    }

    func testClosedIconsAreRemovedAndNewIconsAreAppended() {
        let suite = "SwissrollTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let order = IconOrder(defaults: defaults)
        order.update([item(1), item(2), item(3)])
        order.update([item(4), item(3), item(1)])
        XCTAssertEqual(order.sorted([item(4), item(3), item(1)]).map(\.windowID), [1, 3, 4])
        XCTAssertEqual(defaults.stringArray(forKey: "iconListOrder")?.count, 3)
    }

    private func item(_ id: UInt32) -> HiddenItem {
        HiddenItem(windowID: id, title: "Item-0", ownerPID: 123, frame: .zero)
    }
}
