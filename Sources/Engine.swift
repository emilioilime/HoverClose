import AppKit
import ApplicationServices

struct CloseTicket {
    let target: Target
    let issued: TimeInterval
    let generation: UInt64
    let point: CGPoint
}
// The event tap reads this result only after the worker signals completion.
private final class OverviewCheck {
    let completed = DispatchSemaphore(value: 0)
    var displays: [AXUIElement]?
}

final class Engine {
    private let lock = NSLock()
    private let actionLock = NSLock()
    private let checkQueue = DispatchQueue(label: "HoverClose.overview-check", qos: .userInteractive)
    private let actionQueue = DispatchQueue(label: "HoverClose.close", qos: .userInitiated)
    private let logQueue = DispatchQueue(label: "HoverClose.log")
    private var tap: CFMachPort?
    private var gate = InputGate()
    private var enabled = false
    private var generation: UInt64 = 0
    private var checkInFlight = false
    var onStateChange: (() -> Void)?
    private var busy = false
    private var message = "正在启动"
    private var closeRequests = 0
    private var cancelled = 0
    private let resolver = WindowResolver()
    let logURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/HoverClose/events.jsonl")
    func record(_ event: String) {
        logQueue.async {
            try? FileManager.default.createDirectory(at: self.logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try! JSONSerialization.data(withJSONObject: ["time": ISO8601DateFormatter().string(from: Date()), "event": event])
            if !FileManager.default.fileExists(atPath: self.logURL.path) { _ = FileManager.default.createFile(atPath: self.logURL.path, contents: nil) }
            if let file = try? FileHandle(forWritingTo: self.logURL) {
                defer { try? file.close() }
                _ = try? file.seekToEnd(); try? file.write(contentsOf: data + Data([10]))
            }
        }
    }
    func state() -> (Bool, String) {
        lock.lock(); defer { lock.unlock() }
        return (enabled, "\(message) · 关闭请求 \(closeRequests)，取消 \(cancelled)")
    }
    func setEnabled(_ value: Bool) {
        actionLock.lock(); defer { actionLock.unlock() }
        lock.lock()
        generation &+= 1
        enabled = value && tap != nil
        gate.reset()
        message = enabled ? "已启用：总览中悬停窗口后按 ⌘W" : "已暂停：键盘直接通过"
        lock.unlock()
        notifyStateChange()
        record(value ? "enable_requested" : "paused_cancel_pending")
    }
    private func notifyStateChange() {
        DispatchQueue.main.async { [weak self] in self?.onStateChange?() }
    }
    func start() {
        Thread.detachNewThread { [self] in
            let mask = [CGEventType.keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown]
                .reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
            let created = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: mask, callback: { _, type, event, context in
                    Unmanaged<Engine>.fromOpaque(context!).takeUnretainedValue().receive(type, event)
                }, userInfo: Unmanaged.passUnretained(self).toOpaque())
            lock.lock()
            guard let created else {
                message = "键盘监听失败：请授权后重启"
                lock.unlock()
                notifyStateChange()
                record("tap_create_failed")
                return
            }
            tap = created
            enabled = true
            message = "已启用：总览中悬停窗口后按 ⌘W"
            lock.unlock()
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: created, enable: true)
            notifyStateChange()
            record("tap_started")
            CFRunLoopRun()
        }
    }
    /// Only invoked for ⌘W events not already intercepted. No lock is held across the wait.
    private func checkOverview() -> [AXUIElement]? {
        lock.lock()
        guard !checkInFlight else { lock.unlock(); return nil }
        checkInFlight = true
        lock.unlock()

        let check = OverviewCheck()
        checkQueue.async {
            check.displays = self.resolver.overview()
            self.lock.lock()
            self.checkInFlight = false
            self.lock.unlock()
            check.completed.signal()
        }
        guard check.completed.wait(timeout: .now() + .milliseconds(75)) == .success else { return nil }
        return check.displays
    }

    private func receive(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let passthrough = Unmanaged.passUnretained(event)
        lock.lock()
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            enabled = false
            generation &+= 1
            gate.reset()
            message = "系统已停用监听，请退出后重启"
            lock.unlock()
            notifyStateChange()
            record("tap_disabled_no_auto_retry")
            return passthrough
        }

        let mouseDown = type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown
        let key = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let down = type == .keyDown
        if mouseDown || (down && key == 53) {
            generation &+= 1
            lock.unlock()
            return passthrough
        }
        guard key == 13 else { lock.unlock(); return passthrough }

        let modifiers = event.flags.intersection([.maskCommand, .maskControl, .maskShift, .maskAlternate])
        let commandOnly = modifiers == .maskCommand
        let repeatKey = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        guard enabled, down, commandOnly, !(repeatKey && gate.suppressedW) else {
            let decision = gate.handle(key: key, down: down, commandOnly: commandOnly,
                                       repeatKey: repeatKey, overviewFresh: false, enabled: enabled)
            lock.unlock()
            return decision.consume ? nil : passthrough
        }

        let issued = uptime()
        let point = event.location
        let version = generation
        lock.unlock()

        let displays = checkOverview()

        lock.lock()
        // Missing or timed out AX results cannot authorize a close or leak the
        // shortcut behind a potentially visible Mission Control session.
        let intercept = displays?.isEmpty != true
        let decision = gate.handle(key: key, down: true, commandOnly: true,
                                   repeatKey: repeatKey, overviewFresh: intercept, enabled: enabled)
        let shouldClose = decision.close && !busy && enabled && version == generation
            && displays?.isEmpty == false
        if shouldClose { busy = true }
        if enabled && displays == nil {
            message = "无法确认总览状态，请重试 ⌘W"
        } else if enabled && !intercept {
            message = "已启用：总览中悬停窗口后按 ⌘W"
        }
        lock.unlock()

        if shouldClose, let displays {
            actionQueue.async { self.resolveAndClose(displays, at: point, issued: issued, generation: version) }
        }
        notifyStateChange()
        return decision.consume ? nil : passthrough
    }

    private func resolveAndClose(_ displays: [AXUIElement], at point: CGPoint,
                                 issued: TimeInterval, generation version: UInt64) {
        defer { lock.lock(); busy = false; lock.unlock() }
        lock.lock()
        let ready = TicketPolicy.valid(now: uptime(), issued: issued, enabled: enabled,
                                       ticketGeneration: version, generation: generation)
        lock.unlock()
        guard ready,
              let pointer = CGEvent(source: nil)?.location,
              hypot(pointer.x - point.x, pointer.y - point.y) < 5,
              let thumbnail = resolver.hovered(displays, at: point),
              let target = resolver.resolve(thumbnail) else { cancel(); return }
        execute(CloseTicket(target: target, issued: issued, generation: version, point: point))
    }

    private func authorized(_ ticket: CloseTicket) -> Bool {
        // Caller holds lock. No future event can refresh this ticket's timestamp.
        TicketPolicy.valid(now: uptime(), issued: ticket.issued, enabled: enabled, ticketGeneration: ticket.generation, generation: generation)
    }
    private func execute(_ ticket: CloseTicket) {
        lock.lock(); let initiallyValid = authorized(ticket); lock.unlock()
        guard initiallyValid else { cancel(); return }
        guard resolver.validate(ticket.target, at: ticket.point) else { cancel(); return }
        let pointer = CGEvent(source: nil)?.location ?? .zero
        guard hypot(pointer.x - ticket.point.x, pointer.y - ticket.point.y) < 5 else { cancel(); return }
        // Serialize pause without holding the input state lock during AX IPC.
        actionLock.lock(); defer { actionLock.unlock() }
        lock.lock()
        let valid = authorized(ticket)
        lock.unlock()
        guard valid else { cancel(); return }
        let result = AXUIElementPerformAction(ticket.target.button, kAXPressAction as CFString)
        lock.lock()
        closeRequests += 1
        generation &+= 1
        message = result == .success ? "已请求关闭目标窗口" : "关闭请求失败；不会重试"
        lock.unlock()
        notifyStateChange()
        record("close_request pid=\(ticket.target.pid) result=\(result.rawValue)")
    }
    private func cancel() {
        lock.lock(); cancelled += 1; message = "目标或状态已变化，取消关闭"; lock.unlock()
        notifyStateChange()
        record("close_cancelled")
    }
}
