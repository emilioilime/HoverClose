import Foundation

var checks = 0
func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    guard condition() else { fatalError(label) }
    checks += 1
    print("PASS: \(label)")
}
let windows = [
    WindowIdentity(pid: 1, number: 100, title: "Same", bundleID: "browser"),
    WindowIdentity(pid: 1, number: 101, title: "Same", bundleID: "browser"),
    WindowIdentity(pid: 2, number: 102, title: "Same", bundleID: "editor")
]
check(TargetPolicy.match(number: nil, title: "Same", bundleID: "browser", candidates: windows) == nil, "Duplicate browser titles cannot close arbitrary window")
check(TargetPolicy.match(number: nil, title: "Same", bundleID: "editor", candidates: windows) == 2, "Hovered app wins over previously active browser")
check(TargetPolicy.match(number: nil, title: "Same", bundleID: nil, candidates: windows) == nil, "Missing identity fails closed")
check(TargetPolicy.match(number: 100, title: "Same", bundleID: "editor", candidates: windows) == nil, "Conflicting IDs fail closed")
check(TargetPolicy.match(number: 101, title: "Same", bundleID: "browser", candidates: windows) == 1, "Window ID disambiguates duplicate titles")
check(TargetPolicy.match(number: 999, title: "Same", bundleID: "editor", candidates: windows) == nil, "Stale ID cannot fall back to title")
check(TargetPolicy.match(number: nil, title: "", bundleID: "editor", candidates: windows) == nil, "Empty title fails closed")
check(TargetPolicy.match(number: 100, title: "Same", bundleID: "browser", candidates: [windows[0], windows[0]]) == nil, "Duplicate exact identities fail closed")
var gate = InputGate()
func event(_ key: Int = 13, down: Bool = true, command: Bool = true,
           repeating: Bool = false, overview: Bool = true, enabled: Bool = true) -> (consume: Bool, close: Bool) {
    gate.handle(key: key, down: down, commandOnly: command, repeatKey: repeating,
                overviewFresh: overview, enabled: enabled)
}
check(!event(overview: false).consume, "Normal desktop Cmd W passes through")
check(!event(command: false).consume, "Plain W and other modifiers pass through")
let first = event()
check(first.consume && first.close, "Fresh Cmd W is consumed and issues exactly one close")
let held = event(repeating: true, overview: false)
check(held.consume && !held.close, "Command repeat cannot leak after overview exits")
check(event(down: false, command: false, overview: false).consume, "Matching key up is consumed even after Command released")
check(!event(down: false).consume, "Unrelated key up passes through")
let repeatFirst = event(repeating: true)
check(repeatFirst.consume && !repeatFirst.close, "Held shortcut entering overview never closes a window")
check(!event(command: false, overview: false).consume, "Lost keyUp cannot swallow a fresh ordinary W")
_ = event()
let plainRepeat = event(command: false, repeating: true)
check(!plainRepeat.consume && !plainRepeat.close, "Releasing Command during repeat restores ordinary W")
check(!event(down: false, command: false).consume, "Plain repeat has a matching passed-through keyUp")
_ = event()
check(!event(overview: false).consume, "Fresh desktop Cmd W recovers after lost keyUp")
_ = event()
gate.reset()
check(!event(down: false).consume, "Tap reset clears pending suppression")
_ = event()
check(!event(enabled: false).consume, "Pause passes input immediately")
check(!event(down: false).consume, "Pause also clears old suppression")
_ = event()
var unrelatedPass = true
for key in 0..<256 where key != 13 {
    for down in [true, false] {
        for command in [true, false] {
            let result = event(key, down: down, command: command, repeating: true)
            unrelatedPass = unrelatedPass && !result.consume && !result.close
        }
    }
}
check(unrelatedPass, "All 255 unrelated keycodes pass through in every tested phase and modifier state")
check(event(down: false).consume, "Unrelated keys do not corrupt the suppressed W sequence")
check(SnapshotPolicy.fresh(now: 1.1, sampled: 1, active: true), "Fresh overview snapshot permits interception")
check(!SnapshotPolicy.fresh(now: 1.19, sampled: 1, active: true), "Stale snapshot cannot keep interception active")
check(!SnapshotPolicy.fresh(now: 1, sampled: 1, active: false), "Inactive snapshot cannot permit interception")
check(!SnapshotPolicy.fresh(now: 1, sampled: 2, active: true), "Future snapshot fails closed")
check(!SnapshotPolicy.fresh(now: .nan, sampled: 1, active: true), "Invalid snapshot clock fails closed")
check(!SnapshotPolicy.fresh(now: 1, sampled: -.infinity, active: true), "Uninitialized snapshot fails closed")
check(TicketPolicy.valid(now: 1.2, issued: 1, enabled: true, ticketGeneration: 4, generation: 4), "Fresh ticket is eligible")
check(!TicketPolicy.valid(now: 1.36, issued: 1, enabled: true, ticketGeneration: 4, generation: 4), "Delayed ticket cannot close a later window")
check(!TicketPolicy.valid(now: 1.2, issued: 1, enabled: false, ticketGeneration: 4, generation: 4), "Pause cancels queued close")
check(!TicketPolicy.valid(now: 1.2, issued: 1, enabled: true, ticketGeneration: 4, generation: 5), "Overview exit or restart cancels old generation")
check(!TicketPolicy.valid(now: 1, issued: 2, enabled: true, ticketGeneration: 4, generation: 4), "Future ticket fails closed")
check(!TicketPolicy.valid(now: .infinity, issued: 1, enabled: true, ticketGeneration: 4, generation: 4), "Invalid ticket clock fails closed")


let blank = [WindowIdentity(pid: 9, number: nil, title: "", bundleID: "uu")]
check(TargetPolicy.match(number: nil, title: "", bundleID: "uu", candidates: blank) == 0, "One explicit empty title resolves within the identified app")
check(TargetPolicy.match(number: nil, title: "", bundleID: "uu", candidates: blank + blank) == nil, "Multiple empty titles never guess")

print("38 policy checks passed")
