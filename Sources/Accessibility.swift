import AppKit
import ApplicationServices
import Darwin

func uptime() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
func ax(_ node: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(node, name as CFString, &value) == .success else { return nil }
    return value
}
func axString(_ node: AXUIElement, _ name: String) -> String { ax(node, name) as? String ?? "" }
func axNode(_ value: CFTypeRef?) -> AXUIElement? {
    guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
}
func axChildren(_ node: AXUIElement) -> [AXUIElement] { ax(node, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
func axFrame(_ node: AXUIElement) -> CGRect? {
    guard let p = ax(node, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
          let s = ax(node, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
    var point = CGPoint.zero, size = CGSize.zero
    guard AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
    return CGRect(origin: point, size: size)
}
struct Target {
    let thumbnail: AXUIElement
    let window: AXUIElement
    let button: AXUIElement
    let pid: pid_t
    let title: String
    func same(as other: Target) -> Bool { pid == other.pid && CFEqual(window, other.window) && CFEqual(thumbnail, other.thumbnail) }
}
final class WindowResolver {
    private let applications = ApplicationRegistry()
    func application(_ pid: pid_t) -> AXUIElement { applications.element(for: pid) }

    // nil means AX could not establish whether Mission Control is visible.
    func overview() -> [AXUIElement]? {
        var result: [AXUIElement] = []
        var incomplete = false

        func attribute<T>(_ node: AXUIElement, _ key: String) -> T? {
            var value: CFTypeRef?
            switch AXUIElementCopyAttributeValue(node, key as CFString, &value) {
            case .success:
                return value as? T
            case .noValue, .attributeUnsupported:
                return nil
            default:
                incomplete = true
                return nil
            }
        }

        func children(_ node: AXUIElement) -> [AXUIElement] {
            attribute(node, kAXChildrenAttribute) ?? []
        }
        func identifier(_ node: AXUIElement) -> String? {
            attribute(node, kAXIdentifierAttribute)
        }
        func appendDisplay(_ node: AXUIElement) {
            if children(node).contains(where: { identifier($0) == "mc.spaces" }) {
                result.append(node)
            }
        }

        let hostID = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
            ? "com.apple.WindowManager" : "com.apple.dock"
        let hosts = NSRunningApplication.runningApplications(withBundleIdentifier: hostID)
        guard !hosts.isEmpty else { return nil }
        for host in hosts {
            for node in children(application(host.processIdentifier)) {
                switch identifier(node) {
                case "mc":
                    for display in children(node) where identifier(display) == "mc.display" {
                        appendDisplay(display)
                    }
                case "mc.display":
                    appendDisplay(node)
                default:
                    break
                }
            }
        }
        return incomplete ? nil : result
    }
    func displays() -> [AXUIElement] { overview() ?? [] }
    func thumbnails(_ display: AXUIElement) -> [AXUIElement] {
        axChildren(display).flatMap { child -> [AXUIElement] in
            if axString(child, kAXIdentifierAttribute) == "mc.windows" { return axChildren(child) }
            return axString(child, kAXIdentifierAttribute).contains(".space.") ? [child] : []
        }
    }
    func hovered(_ displays: [AXUIElement], at point: CGPoint) -> AXUIElement? {
        var hits: [AXUIElement] = []
        for display in displays where axFrame(display)?.contains(point) == true {
            var pid: pid_t = 0
            AXUIElementGetPid(display, &pid)
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(application(pid), Float(point.x), Float(point.y), &hit) == .success else { continue }
            // Read immediate membership once. Do not fetch every other thumbnail's
            // AXIdentifier just to validate the element returned by the system hit-test.
            let members = axChildren(display)
            for _ in 0..<5 {
                guard let node = hit else { break }
                let parent = axNode(ax(node, kAXParentAttribute))
                let direct = members.contains { CFEqual($0, node) }
                let inLegacyWindows = parent.map { group in
                    members.contains { CFEqual($0, group) } && axString(group, kAXIdentifierAttribute) == "mc.windows"
                } ?? false
                let isThumbnail = inLegacyWindows || (direct && axString(node, kAXIdentifierAttribute).contains(".space."))
                if isThumbnail, axFrame(node)?.contains(point) == true {
                    if !hits.contains(where: { CFEqual($0, node) }) { hits.append(node) }
                    break
                }
                hit = parent
            }
        }
        return hits.count == 1 ? hits[0] : nil
    }
    private static let getWindowID: (@convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError)? = {
        // Read-only, undocumented system symbol. Optional: fail closed if unavailable.
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError).self)
    }()
    func resolve(_ thumbnail: AXUIElement) -> Target? {
        let identifier = axString(thumbnail, kAXIdentifierAttribute)
        let bundle = identifier.range(of: ".space.", options: .backwards).map { String(identifier[..<$0.lowerBound]) }
        let titleValue = ax(thumbnail, kAXTitleAttribute) as? String
        let title = titleValue ?? ""
        // macOS 27 Mission Control exposes the real WindowServer ID as 'wid'.
        let number = ((ax(thumbnail, "wid") ?? ax(thumbnail, "AXWindowNumber")) as? NSNumber)?.uint32Value
        // Fetch just the explicit WindowServer ID instead of every window on every Space.
        let cgWindows = number.flatMap {
            CGWindowListCopyWindowInfo(.optionIncludingWindow, $0) as? [[String: Any]]
        } ?? []
        let ownerPID = number.flatMap { id in
            cgWindows.first { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id }
        }.flatMap { ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value }
        func windowNumber(_ window: AXUIElement) -> UInt32? {
            if let id = ax(window, "AXWindowNumber") as? NSNumber { return id.uint32Value }
            var id: CGWindowID = 0
            guard let query = Self.getWindowID, query(window, &id) == .success, id != 0 else { return nil }
            return id
        }
        guard number != nil || titleValue != nil else { return nil }
        guard bundle != nil || number != nil else { return nil }
        var identities: [WindowIdentity] = [], nodes: [AXUIElement] = []
        let owners: [ApplicationRegistry.Entry]
        if let pid = ownerPID {
            owners = [ApplicationRegistry.Entry(pid: pid, bundleID: nil, element: application(pid))]
        } else {
            owners = applications.matching(bundleID: bundle)
        }
        for owner in owners {
            for window in ax(owner.element, kAXWindowsAttribute) as? [AXUIElement] ?? [] {
                guard axString(window, kAXRoleAttribute) == kAXWindowRole else { continue }
                let titleAttribute = ax(window, kAXTitleAttribute) as? String
                guard number != nil || titleAttribute != nil else { continue }
                nodes.append(window)
                identities.append(WindowIdentity(pid: owner.pid, number: windowNumber(window),
                                                 title: titleAttribute ?? "", bundleID: owner.bundleID))
            }
        }
        guard let index = TargetPolicy.match(number: number, title: title, bundleID: ownerPID == nil ? bundle : nil, candidates: identities),
              let button = axNode(ax(nodes[index], kAXCloseButtonAttribute)), (ax(button, kAXEnabledAttribute) as? Bool) == true else { return nil }
        return Target(thumbnail: thumbnail, window: nodes[index], button: button, pid: identities[index].pid, title: identities[index].title)
    }
    func validate(_ target: Target, at point: CGPoint) -> Bool {
        let roots = displays()
        guard let thumbnail = hovered(roots, at: point), CFEqual(thumbnail, target.thumbnail),
              let current = resolve(thumbnail), current.same(as: target),
              current.title == target.title, CFEqual(current.button, target.button) else { return false }
        return true
    }
    func inspect() -> [[String: Any]] {
        displays().flatMap { display in thumbnails(display).map { thumbnail in
            let rect = axFrame(thumbnail) ?? .zero
            let title = axString(thumbnail, kAXTitleAttribute)
            let target = resolve(thumbnail)
            return ["identifier": axString(thumbnail, kAXIdentifierAttribute),
                    "testTitle": (title.hasPrefix("HoverClose Test") || axString(thumbnail, kAXIdentifierAttribute).hasPrefix("local.emilio.HoverCloseTestFixture.")) ? title : "(private)",
                    "titleEmpty": title.isEmpty,
                    "x": rect.midX, "y": rect.midY, "width": rect.width, "height": rect.height,
                    "resolvable": target != nil,
                    "hitSelf": hovered([display], at: CGPoint(x: rect.midX, y: rect.midY)).map { CFEqual($0, thumbnail) } ?? false]
        }}
    }
}
