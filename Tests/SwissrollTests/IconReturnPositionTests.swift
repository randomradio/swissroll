import XCTest
@testable import Swissroll

final class IconReturnPositionTests: XCTestCase {
    func testRestoresByWindowIdentityEvenWithDuplicateTitlesAndChangedCoordinates() {
        let items = (1...4).map { item(UInt32($0)) }
        let position = IconReturnPosition(item: items[1], items: items)
        let current = [item(1, x: -1100), item(3, x: -1040), item(4, x: -1000)]
        let destination = position.destination(in: current, divider: item(9))
        XCTAssertEqual(destination.0.windowID, 3)
        XCTAssertEqual(destination.0.frame.minX, -1040)
        XCTAssertEqual(destination.1, .left)
    }

    func testClosedNeighboursUseNearestSurvivorThenDivider() {
        let items = (1...4).map { item(UInt32($0)) }
        let position = IconReturnPosition(item: items[1], items: items)
        XCTAssertEqual(position.destination(in: [items[0], items[3]], divider: item(9)).0.windowID, 4)
        let left = position.destination(in: [items[0]], divider: item(9))
        XCTAssertEqual(left.0.windowID, 1)
        XCTAssertEqual(left.1, .right)
        XCTAssertEqual(position.destination(in: [], divider: item(9)).0.windowID, 9)
        let reusedID = HiddenItem(windowID: 3, title: "Item-0", ownerPID: 999, frame: .zero)
        XCTAssertEqual(position.destination(in: [reusedID], divider: item(9)).0.windowID, 9)
    }

    private func item(_ id: UInt32, x: CGFloat? = nil) -> HiddenItem {
        HiddenItem(windowID: id, title: "Item-0", ownerPID: 123,
                   frame: CGRect(x: x ?? CGFloat(id) * 40, y: 0, width: 40, height: 33))
    }
}
