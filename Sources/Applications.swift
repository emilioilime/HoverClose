import AppKit
import ApplicationServices

/// Cache process identities and AX application handles, never window/overview state.
/// Workspace notifications replace entries when apps launch, exit or restart.
final class ApplicationRegistry {
    struct Entry {
        let pid: pid_t
        let bundleID: String?
        let element: AXUIElement
    }
    private let lock = NSLock()
    private var entries: [pid_t: Entry] = [:]
    private var observers: [NSObjectProtocol] = []
    private let center = NSWorkspace.shared.notificationCenter

    init() {
        observers.append(center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.insert(app)
        })
        observers.append(center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self.lock.lock(); self.entries.removeValue(forKey: app.processIdentifier); self.lock.unlock()
        })
        for app in NSWorkspace.shared.runningApplications { insert(app) }
    }
    deinit { for observer in observers { center.removeObserver(observer) } }
    private func insert(_ app: NSRunningApplication) {
        guard !app.isTerminated else { return }
        let node = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(node, 0.025)
        let entry = Entry(pid: app.processIdentifier, bundleID: app.bundleIdentifier, element: node)
        lock.lock(); entries[entry.pid] = entry; lock.unlock()
    }
    func matching(bundleID: String?) -> [Entry] {
        lock.lock(); defer { lock.unlock() }
        return entries.values.filter { bundleID == nil || $0.bundleID == bundleID }
    }
    func overviewHosts() -> [Entry] {
        lock.lock(); defer { lock.unlock() }
        return entries.values.filter { $0.bundleID == "com.apple.WindowManager" || $0.bundleID == "com.apple.dock" }
    }
    func element(for pid: pid_t) -> AXUIElement {
        lock.lock(); let cached = entries[pid]?.element; lock.unlock()
        if let cached { return cached }
        // Exact owner-PID lookup can include helpers absent from Workspace's list.
        let node = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(node, 0.025)
        return node
    }
}
