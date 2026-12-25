import Foundation

/// Keep the list stable when macOS returns an activated icon at a new position.
final class IconOrder {
    private let defaults: UserDefaults
    private var keys: [String]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        keys = defaults.stringArray(forKey: "iconListOrder") ?? []
    }

    func update(_ allItems: [HiddenItem]) {
        let current = Set(allItems.map(\.orderKey))
        var seen = Set<String>()
        let retained = keys.filter { current.contains($0) && seen.insert($0).inserted }
        let added = allItems.map(\.orderKey).filter { seen.insert($0).inserted }
        let next = retained + added
        if next != keys {
            keys = next
            defaults.set(keys, forKey: "iconListOrder")
        }
    }

    func sorted(_ items: [HiddenItem]) -> [HiddenItem] {
        let ranks = Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($1, $0) })
        return items.sorted {
            let left = ranks[$0.orderKey] ?? Int.max
            let right = ranks[$1.orderKey] ?? Int.max
            return left == right ? $0.frame.minX < $1.frame.minX : left < right
        }
    }
}
