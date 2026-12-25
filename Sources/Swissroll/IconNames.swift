import ApplicationServices
import Foundation

struct IconApplication: Sendable {
    let pid: pid_t
    let name: String
}

enum IconNames {
    // Enrich unnamed hosted icons without blocking either window's main thread.
    static func resolve(_ items: [HiddenItem], applications: [IconApplication]) -> [String: String] {
        guard AXIsProcessTrusted() else { return [:] }
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        var candidates: [(name: String, frame: CGRect)] = []
        for app in applications {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { break }
            let application = AXUIElementCreateApplication(app.pid)
            AXUIElementSetMessagingTimeout(application, 0.03)
            guard let bar = value(application, kAXExtrasMenuBarAttribute),
                  CFGetTypeID(bar) == AXUIElementGetTypeID(),
                  let children = value(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] else { continue }
            for child in children {
                guard !Task.isCancelled, ContinuousClock.now < deadline else { break }
                guard (value(child, kAXRoleAttribute) as? String) == kAXMenuBarItemRole,
                      (value(child, kAXEnabledAttribute) as? Bool) != false else { continue }
                guard let position = value(child, kAXPositionAttribute),
                      let size = value(child, kAXSizeAttribute),
                      CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { continue }
                var point = CGPoint.zero
                var dimensions = CGSize.zero
                guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
                      AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else { continue }
                let frame = CGRect(origin: point, size: dimensions)
                candidates.append((app.name, frame))
            }
        }
        return match(items, candidates: candidates)
    }

    static func match(_ items: [HiddenItem], candidates: [(name: String, frame: CGRect)]) -> [String: String] {
        var result: [String: String] = [:]
        for item in items {
            let matches = candidates.filter { framesMatch(item.frame, $0.frame) }
            let names = Set(matches.map(\.name))
            guard names.count == 1, let name = names.first,
                  matches.allSatisfy({ candidate in
                      items.filter { framesMatch($0.frame, candidate.frame) }.count == 1
                  }) else { continue }
            result[item.orderKey] = name
        }
        return result
    }

    static func framesMatch(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        // AX describes the button inside the full-height hosted window.
        abs(lhs.midX - rhs.midX) < 2 && lhs.insetBy(dx: -1, dy: -1).contains(rhs)
            && rhs.width >= 4 && rhs.height >= 4
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }
}
