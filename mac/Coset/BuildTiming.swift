import Foundation

/// Incoming edits sync immediately. Only their typesetting waits for a pause.
/// Local input takes priority, and both paths make progress during long bursts.
struct BuildTiming {
    private var first: TimeInterval?
    private var local = false
    mutating func delay(
        remote: Bool, removingPassage: Bool = false, warm: Bool = false, busy: Bool = false, page: Bool = false,
        resumeNow: Bool = false, now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> TimeInterval? {
        if remote && local { return nil }  // Keep the earlier local timer.
        if !remote { local = true }
        let start = first ?? now
        first = start
        // A separate delete and paste has no Vim change boundary. Give a
        // large deletion a short grace period. A paste immediately restores
        // the normal typing delay, including during a stream of edits.
        // An idle warm worker can start on the next run loop. Coalesce
        // keystrokes while a previous build is still consuming its input.
        // A verified checkpoint can finish the whole PDF alongside the
        // first edit. Wait for a pause on subsequent keys in the burst.
        let pageDelay: TimeInterval = resumeNow && !busy ? 0.02 : 0.15
        let localDelay: TimeInterval = page ? pageDelay : warm ? (busy ? 0.045 : 0.004) : 0.095
        let idle: TimeInterval = local && !removingPassage ? localDelay : 0.62
        let maximum: TimeInterval = local ? (removingPassage || page ? 0.9 : (warm ? 0.16 : 0.42)) : 2
        return min(idle, max(0, maximum - (now - start)))
    }
}
