import Foundation

struct WindowIdentity: Equatable {
    let pid: Int32
    let number: UInt32?
    let title: String
    let bundleID: String?
}

enum TargetPolicy {
    // Never fall back to the active app, window order, or fuzzy title matching.
    static func match(number: UInt32?, title: String, bundleID: String?,
                      candidates: [WindowIdentity]) -> Int? {
        let matches = candidates.indices.filter { i in
            let c = candidates[i]
            if let bundleID, c.bundleID != bundleID { return false }
            if let number { return c.number == number }
            return bundleID != nil && c.title == title
        }
        return matches.count == 1 ? matches[0] : nil
    }
}

/// Synchronous policy: no cross-process AX or UI work belongs here.
struct InputGate {
    private var suppressedW = false
    mutating func handle(key: Int, down: Bool, commandOnly: Bool,
                         repeatKey: Bool, overviewFresh: Bool,
                         enabled: Bool) -> (consume: Bool, close: Bool) {
        guard enabled else { reset(); return (false, false) }
        guard key == 13 else { return (false, false) }
        if !down {
            let consume = suppressedW
            reset()
            return (consume, false)
        }
        // New physical presses recover from a missing keyUp.
        if !repeatKey { reset() }
        // Releasing Command during a held key must restore ordinary typing.
        guard commandOnly else { reset(); return (false, false) }
        if suppressedW { return (true, false) }
        guard overviewFresh else { return (false, false) }
        suppressedW = true
        return (true, !repeatKey)
    }
    mutating func reset() { suppressedW = false }
}

enum TicketPolicy {
    static let maximumAge: TimeInterval = 0.35
    static func valid(now: TimeInterval, issued: TimeInterval, enabled: Bool,
                      ticketGeneration: UInt64, generation: UInt64) -> Bool {
        guard enabled, ticketGeneration == generation, now.isFinite, issued.isFinite else { return false }
        let age = now - issued
        return age >= 0 && age < maximumAge
    }
}

enum SnapshotPolicy {
    static let maximumAge: TimeInterval = 0.18
    static func fresh(now: TimeInterval, sampled: TimeInterval, active: Bool) -> Bool {
        guard active, now.isFinite, sampled.isFinite else { return false }
        let age = now - sampled
        return age >= 0 && age < maximumAge
    }
}
