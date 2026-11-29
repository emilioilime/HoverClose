import AppKit
import ApplicationServices

struct CloseTicket {
    let target: Target
    let issued: TimeInterval
    let generation: UInt64
    let point: CGPoint
}
final class Engine {
    private let lock = NSLock()
    private let actionLock = NSLock()
    private let scanQueue = DispatchQueue(label: "HoverClose.scan", qos: .userInteractive)
    private let actionQueue = DispatchQueue(label: "HoverClose.close", qos: .userInitiated)
    private let logQueue = DispatchQueue(label: "HoverClose.log")
    private var monitor: DispatchSourceTimer?
    private var tap: CFMachPort?
    private var loop: CFRunLoop?
    private var gate = InputGate()
    private var enabled = false
    private var generation: UInt64 = 0
    private var snapshot: OverviewScan?
    // Interception and action eligibility have different lifetimes. Losing a target
    // sample must not leak Cmd-W to the app behind an observed open overview.
    private var overviewKnownActive = false
    private var lastOverviewSample: TimeInterval = -.infinity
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
        if enabled && overviewKnownActive && uptime() - lastOverviewSample > 1 {
            return (enabled, "总览检测暂时无响应：保留 ⌘W 拦截，暂停关闭；普通输入不受影响")
        }
        return (enabled, "\(message) · 关闭请求 \(closeRequests)，取消 \(cancelled)")
    }
    func setEnabled(_ value: Bool) {
        actionLock.lock(); defer { actionLock.unlock() }
        lock.lock()
        generation &+= 1
        enabled = value && tap != nil
        snapshot = nil
        overviewKnownActive = false
        lastOverviewSample = -.infinity
        gate.reset()
        message = enabled ? "已启用：等待窗口总览" : "已暂停：键盘直接通过"
        lock.unlock()
        record(value ? "enable_requested" : "paused_cancel_pending")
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
            guard let created else { message = "键盘监听失败：请授权后重启"; lock.unlock(); record("tap_create_failed"); return }
            tap = created
            loop = CFRunLoopGetCurrent()
            enabled = true
            message = "已启用：等待窗口总览"
            lock.unlock()
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: created, enable: true)
            record("tap_started")
            CFRunLoopRun()
        }
        let timer = DispatchSource.makeTimerSource(queue: scanQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(45), leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in self?.sample() }
        monitor = timer
        timer.resume()
    }
    private func sample() {
        lock.lock(); let shouldScan = enabled; let version = generation; lock.unlock()
        guard shouldScan else { return }
        let sample = resolver.scan()
        lock.lock(); defer { lock.unlock() }
        guard enabled, version == generation else { return }
        if overviewKnownActive != sample.active { generation &+= 1 }
        overviewKnownActive = sample.active
        lastOverviewSample = sample.started
        snapshot = sample
        message = sample.active ? (sample.target == nil ? "总览：目标不明确，不执行关闭" : "总览：目标已锁定，按 ⌘W 关闭") : "已启用：普通桌面不拦截 ⌘W"
    }
    private func receive(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        // All holders keep this lock limited to in-memory state; no AX, file IO or
        // main-thread calls run under it. Contention must not leak a protected Cmd-W.
        lock.lock()
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            enabled = false; generation &+= 1; snapshot = nil; gate.reset()
            overviewKnownActive = false
            message = "系统已停用监听，请退出后重启"
            lock.unlock(); record("tap_disabled_no_auto_retry")
            return Unmanaged.passUnretained(event)
        }
        let mouseDown = type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown
        let key = Int(event.getIntegerValueField(.keyboardEventKeycode))
        if mouseDown || (type == .keyDown && key == 53) {
            // Selection/dismissal cancels pending work before forwarding the event.
            // Keep the known-active guard until the next scan confirms overview exit.
            generation &+= 1
            snapshot = nil
            lock.unlock()
            return Unmanaged.passUnretained(event)
        }
        let now = uptime()
        let modifiers = event.flags.intersection([.maskCommand, .maskControl, .maskShift, .maskAlternate])
        let fresh = snapshot.map { SnapshotPolicy.fresh(now: now, sampled: $0.started, active: $0.active) } ?? false
        let decision = gate.handle(key: key, down: type == .keyDown,
                                   commandOnly: modifiers == .maskCommand, repeatKey: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                                   overviewFresh: overviewKnownActive, enabled: enabled)
        var ticket: CloseTicket?
        if decision.close, fresh, !busy, let sample = snapshot, let target = sample.target,
           hypot(sample.point.x - event.location.x, sample.point.y - event.location.y) < 5 {
            ticket = CloseTicket(target: target, issued: now, generation: generation, point: event.location)
            busy = true
        }
        lock.unlock()
        if let ticket { actionQueue.async { self.execute(ticket) } }
        return decision.consume ? nil : Unmanaged.passUnretained(event)
    }
    private func authorized(_ ticket: CloseTicket) -> Bool {
        // Caller holds lock. No future event can refresh this ticket's timestamp.
        TicketPolicy.valid(now: uptime(), issued: ticket.issued, enabled: enabled, ticketGeneration: ticket.generation, generation: generation)
    }
    private func execute(_ ticket: CloseTicket) {
        defer { lock.lock(); busy = false; lock.unlock() }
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
        snapshot = nil
        message = result == .success ? "已请求关闭目标窗口" : "关闭请求失败；不会重试"
        lock.unlock()
        record("close_request pid=\(ticket.target.pid) result=\(result.rawValue)")
    }
    private func cancel() {
        lock.lock(); cancelled += 1; message = "目标或状态已变化，取消关闭"; lock.unlock()
        record("close_cancelled")
    }
}
