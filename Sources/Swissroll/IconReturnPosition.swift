import CoreGraphics

struct IconReturnPosition {
    private let left: [String]
    private let right: [String]

    init(item: HiddenItem, items: [HiddenItem]) {
        let ordered = items.sorted { $0.frame.minX < $1.frame.minX }
        let index = ordered.firstIndex { $0.orderKey == item.orderKey }!
        left = ordered[..<index].reversed().map(\.orderKey)
        right = ordered.dropFirst(index + 1).map(\.orderKey)
    }

    func destination(in items: [HiddenItem], divider: HiddenItem) -> (HiddenItem, HiddenItems.MoveSide) {
        let current = Dictionary(uniqueKeysWithValues: items.map { ($0.orderKey, $0) })
        if let next = right.compactMap({ current[$0] }).first { return (next, .left) }
        if let previous = left.compactMap({ current[$0] }).first { return (previous, .right) }
        return (divider, .left)
    }
}
