import AppKit
import ApplicationServices

final class AppDelegate: NSObject, NSApplicationDelegate {
    let engine = Engine()
    var item: NSStatusItem!
    var status: NSMenuItem!
    var toggle: NSMenuItem!
    var timer: Timer?
    var started = false
    var lastStateData: Data?
    let stateWriter = DispatchQueue(label: "HoverClose.status-file", qos: .utility)
    func applicationDidFinishLaunching(_ notification: Notification) {
        let siblings = NSRunningApplication.runningApplications(withBundleIdentifier: "local.emilio.HoverClose").filter { $0.processIdentifier != getpid() }
        guard siblings.isEmpty else { NSApp.terminate(nil); return }
        NSApp.setActivationPolicy(.accessory)
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "⌘×"
        item.button?.toolTip = "HoverClose 0.2.2 · 总览中悬停窗口后按 ⌘W"
        let menu = NSMenu()
        status = menu.addItem(withTitle: "正在检查权限", action: nil, keyEquivalent: "")
        toggle = menu.addItem(withTitle: "暂停", action: #selector(toggleEnabled), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "辅助功能权限…", action: #selector(permission), keyEquivalent: "")
        menu.addItem(withTitle: "查看关闭记录", action: #selector(logs), keyEquivalent: "")
        menu.addItem(withTitle: "退出 HoverClose", action: #selector(quit), keyEquivalent: "q")
        menu.items.forEach { $0.target = self }
        item.menu = menu
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.refresh() }
        if !AXIsProcessTrusted() { permission() }
    }
    func refresh() {
        let trusted = AXIsProcessTrusted()
        if !started && trusted { started = true; engine.start() }
        let (enabled, message) = engine.state()
        let title = trusted ? message : "未授权：不能识别或关闭窗口"
        let toggleTitle = enabled ? "暂停" : "启用"
        let icon = enabled ? "⌘×" : "⌘–"
        if status.title != title { status.title = title }
        if toggle.title != toggleTitle { toggle.title = toggleTitle }
        if item.button?.title != icon { item.button?.title = icon }
        let state: [String: Any] = ["pid": getpid(), "version": "0.2.2", "enabled": enabled, "trusted": trusted, "status": title]
        let url = engine.logURL.deletingLastPathComponent().appendingPathComponent("status.json")
        if let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys]), data != lastStateData {
            lastStateData = data
            stateWriter.async {
                do {
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: url, options: .atomic)
                } catch {
                    // Retry next refresh without ever blocking keyboard handling.
                    DispatchQueue.main.async { self.lastStateData = nil }
                }
            }
        }
    }
    @objc func toggleEnabled() { engine.setEnabled(!engine.state().0); refresh() }
    @objc func permission() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }
    @objc func logs() { NSWorkspace.shared.selectFile(engine.logURL.path, inFileViewerRootedAtPath: "") }
    @objc func quit() { engine.setEnabled(false); NSApp.terminate(nil) }
}
if CommandLine.arguments.contains("--inspect") {
    let value: [String: Any] = ["trusted": AXIsProcessTrusted(), "windows": WindowResolver().inspect()]
    let data = try! JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
    print(String(data: data, encoding: .utf8)!)
} else {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
