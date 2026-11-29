// Test-only event injection. Not linked into or shipped with HoverClose.
import AppKit
import ApplicationServices

func attr(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var result: CFTypeRef?
    AXUIElementCopyAttributeValue(element, name as CFString, &result)
    return result
}
func fail(_ text: String) -> Never { fputs("REFUSED: \(text)\n", stderr); exit(2) }
let args = CommandLine.arguments
guard args.count >= 4, let pid = Int32(args[1]), let fixture = NSRunningApplication(processIdentifier: pid),
      fixture.bundleIdentifier == "local.emilio.HoverCloseTestFixture" else { fail("A running disposable fixture PID is required") }
let command = args[2]
let mode = args[3]
func mcHit(_ point: CGPoint) -> Bool {
    for app in NSWorkspace.shared.runningApplications where app.bundleIdentifier == "com.apple.WindowManager" || app.bundleIdentifier == "com.apple.dock" {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.1)
        var element: AXUIElement?
        if AXUIElementCopyElementAtPosition(root, Float(point.x), Float(point.y), &element) == .success {
            for _ in 0..<5 {
                guard let node = element else { break }
                let id = attr(node, kAXIdentifierAttribute) as? String ?? ""
                if id.hasPrefix("local.emilio.HoverCloseTestFixture.space.") { return true }
                guard let parent = attr(node, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
                element = (parent as! AXUIElement)
            }
        }
    }
    return false
}
func ensureSafe(_ point: CGPoint) {
    if mode == "desktop" {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { fail("Desktop injection requires fixture foreground, actual=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil") pid=\(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0)") }
    } else if mode == "overview" {
        guard mcHit(point) else { fail("Overview injection requires fixture thumbnail at cursor") }
    } else { fail("Mode must be desktop or overview") }
}
let source = CGEventSource(stateID: .hidSystemState)
if command == "move" {
    guard args.count == 6, let x = Double(args[4]), let y = Double(args[5]) else { fail("move mode x y") }
    let point = CGPoint(x: x, y: y)
    ensureSafe(point)
    CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
} else if command == "key" {
    guard args.count >= 7, let code = UInt16(args[4]), let flags = UInt64(args[5]) else { fail("key mode code flags down|up|repeat|press") }
    ensureSafe(CGEvent(source: nil)!.location)
    let action = args[6]
    func send(_ down: Bool, _ repeatKey: Bool) {
        let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)!
        event.flags = CGEventFlags(rawValue: flags)
        event.setIntegerValueField(.eventSourceUserData, value: 1212372047)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: repeatKey ? 1 : 0)
        event.post(tap: .cghidEventTap)
    }
    if action == "press" { send(true, false); usleep(15000); send(false, false) }
    else if action == "down" { send(true, false) }
    else if action == "up" { send(false, false) }
    else if action == "repeat" { send(true, true) }
    else { fail("Unknown key action") }
} else { fail("Unknown command") }

usleep(100000) // Let WindowServer deliver queued test events before process exit.
