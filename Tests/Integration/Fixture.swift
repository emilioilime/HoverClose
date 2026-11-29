import AppKit

final class FixtureText: NSView {
    var string = "" { didSet { needsDisplay = true } }
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) { string += event.characters ?? "" }
    override func keyUp(with event: NSEvent) {}
    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill(); dirtyRect.fill()
        (string as NSString).draw(at: NSPoint(x: 12, y: 24), withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 20, weight: .regular), .foregroundColor: NSColor.textColor])
    }
}

final class Fixture: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let report: URL
    let commands: URL
    var windows: [NSWindow] = []
    var events: [[String: Any]] = []
    var views: [Int: FixtureText] = [:]
    var timer: Timer?
    var sequence = 0
    init(report: URL, commands: URL) { self.report = report; self.commands = commands }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit test fixture", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)
        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Close test window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu
        main.addItem(fileItem)
        NSApp.mainMenu = main
        for title in ["HoverClose Test Target A", "HoverClose Test Target B", "HoverClose Test Front"] { create(title) }
        windows.last?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            self?.events.append(["kind": event.type == .keyDown ? "keyDown" : "keyUp",
                                 "code": Int(event.keyCode), "flags": event.modifierFlags.rawValue,
                                 "repeat": event.isARepeat, "window": event.window?.title ?? "",
                                 "characters": event.characters ?? "", "sourceTag": event.cgEvent?.getIntegerValueField(.eventSourceUserData) ?? 0, "time": ProcessInfo.processInfo.systemUptime])
            self?.save()
            return event
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
        save()
    }
    func create(_ title: String) {
        let offset = CGFloat(windows.count * 70)
        let window = NSWindow(contentRect: NSRect(x: 130 + offset, y: 220 + offset, width: 560, height: 330),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        window.delegate = self
        let scroll = NSScrollView(frame: window.contentView!.bounds)
        scroll.autoresizingMask = [.width, .height]
        let view = FixtureText(frame: scroll.bounds)
        view.autoresizingMask = [.width, .height]
        view.string = ""
        scroll.documentView = view
        window.contentView!.addSubview(scroll)
        windows.append(window)
        window.makeKeyAndOrderFront(nil)
        views[window.windowNumber] = view
        window.makeFirstResponder(view)
        events.append(["kind": "created", "window": title])
        save()
    }
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        events.append(["kind": "closed", "window": window.title, "number": window.windowNumber,
                       "time": ProcessInfo.processInfo.systemUptime])
        windows.removeAll { $0 === window }
        save()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func tick() {
        if let data = try? Data(contentsOf: commands),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let seq = obj["sequence"] as? Int, seq != sequence {
            sequence = seq
            let command = obj["command"] as? String ?? ""
            if command == "quit" { NSApp.terminate(nil) }
            if command == "create" { create(obj["title"] as? String ?? "HoverClose Test Duplicate") }
            if command == "activate" {
                let title = obj["title"] as? String ?? "HoverClose Test Front"
                windows.first { $0.title == title }?.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
            if command == "clear" { events = []; views.values.forEach { $0.string = "" } }
            events.append(["kind": "command", "sequence": seq, "command": command])
        }
        save()
    }
    func save() {
        var windowStates: [[String: Any]] = []
        for window in windows {
            var entry: [String: Any] = [:]
            entry["title"] = window.title
            entry["number"] = window.windowNumber
            entry["visible"] = window.isVisible
            entry["text"] = views[window.windowNumber]?.string ?? ""
            windowStates.append(entry)
        }
        var state: [String: Any] = [:]
        state["pid"] = ProcessInfo.processInfo.processIdentifier
        state["bundleID"] = Bundle.main.bundleIdentifier ?? ""
        state["frontmost"] = NSApp.isActive
        state["windows"] = windowStates
        state["events"] = events
        state["time"] = ProcessInfo.processInfo.systemUptime
        if let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: report, options: .atomic)
        }
    }
}

guard CommandLine.arguments.count == 3 else { fatalError("Fixture report.json command.json") }
let app = NSApplication.shared
let fixture = Fixture(report: URL(fileURLWithPath: CommandLine.arguments[1]), commands: URL(fileURLWithPath: CommandLine.arguments[2]))
app.delegate = fixture
app.run()
