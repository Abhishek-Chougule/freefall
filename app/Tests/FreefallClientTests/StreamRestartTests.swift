import Foundation
import ScreenCaptureKit
import Testing
@testable import FreefallClient
@testable import FreefallCore

/// Public #2351: ScreenCaptureKit stopped the stream when the Mac was locked,
/// and nothing started it again, so the lock screen stayed the newest frame
/// until Freefall was reopened. A stream that stops by itself is now started
/// again with the same filter and configuration, retried while that fails,
/// and never after stop().
@Suite struct StreamRestartTests {
    final class Box: @unchecked Sendable {
        var asked = 0
        var answers: [Bool] = []
        var pending: ((Bool) -> Void)?
        var logs: [String] = []
    }

    /// A capturer on SecureFieldMaskTests' area whose restarts answer from
    /// `answers` in order (true: the new stream runs), or wait when `hold`.
    func capturer(answers: [Bool], hold: Bool = false) -> (ScreenCapturer, Box) {
        let box = Box()
        box.answers = answers
        let c = ScreenCapturer(options: CaptureOptions(), clock: SessionClock()) { _ in }
        c.display = SecureFieldMaskTests.area
        c.fullDisplay = SecureFieldMaskTests.area
        c.restartRetry = 0.05
        c.onLog = { box.logs.append($0) }
        c.restartStream = { cfg, done in
            box.asked += 1
            #expect(cfg.width == 160 && cfg.height == 120)  // the stream's own configuration
            if hold { box.pending = done; return }
            done(box.answers.isEmpty ? false : box.answers.removeFirst())
        }
        return (c, box)
    }

    /// Wait until what the capture queue was given has run.
    func drain(_ c: ScreenCapturer) { c.queue.sync {} }

    /// Run `body` on the capture queue, as the stream's delegate does.
    func onQueue(_ c: ScreenCapturer, _ body: @escaping () -> Void) {
        c.queue.async(execute: body)
        drain(c)
    }

    @Test func aStreamThatStoppedByItselfIsStartedAgain() {
        let (c, box) = capturer(answers: [true])
        onQueue(c) { c.streamStopped() }
        #expect(box.asked == 1)
        #expect(!c.streamDied && !c.restartPending)
        #expect(box.logs.contains("capture restarted after the system stopped it"))
        c.stop()
    }

    @Test func whileTheScreenStaysLockedItKeepsTrying() async throws {
        let (c, box) = capturer(answers: [false, false, true])
        onQueue(c) { c.streamStopped() }
        #expect(box.asked == 1 && c.streamDied)
        try await Task.sleep(nanoseconds: 400_000_000)  // two retries at 0.05 s
        drain(c)
        #expect(box.asked == 3 && !c.streamDied)
        // The failure is logged once, not on every retry.
        #expect(box.logs.filter { $0.hasPrefix("capture could not restart yet") }.count == 1)
        c.stop()
    }

    @Test func theScreenUnlockingTriesAtOnce() {
        let (c, box) = capturer(answers: [false, true])
        c.restartRetry = 60  // no timed retry within the test
        onQueue(c) { c.streamStopped() }
        #expect(box.asked == 1 && c.streamDied && c.unlockObserver != nil)
        c.screenDidUnlock()  // what the unlock observer calls
        drain(c)
        #expect(box.asked == 2 && !c.streamDied)
        c.stop()
        #expect(c.unlockObserver == nil)
    }

    @Test func stopWinsOverARestart() async throws {
        // Stopped before the stream stops: nothing to restart.
        let (c, box) = capturer(answers: [true])
        c.stop()
        onQueue(c) { c.streamStopped() }
        #expect(box.asked == 0)
        // Stopped while a restart is starting: its answer is ignored.
        let (d, dbox) = capturer(answers: [], hold: true)
        onQueue(d) { d.streamStopped() }
        #expect(dbox.asked == 1 && d.restartPending)
        d.stop()
        onQueue(d) { dbox.pending?(true) }
        #expect(d.streamDied && !d.restartPending)
        // Stopped between failed tries: no more tries.
        let (e, ebox) = capturer(answers: [false, true])
        onQueue(e) { e.streamStopped() }
        e.stop()
        try await Task.sleep(nanoseconds: 200_000_000)
        drain(e)
        #expect(ebox.asked == 1)
    }

    @Test func privateModeRestartsOnlyForTheSameProcess() {
        let (c, box) = capturer(answers: [true])
        var errors: [String] = []
        c.onError = { errors.append($0) }
        c.bound = ProcessIdentity(pid: Int32.max, startSec: 0, startUsec: 0)  // gone
        onQueue(c) { c.streamStopped() }
        #expect(box.asked == 0 && c.stopped)
        #expect(errors == ["capture stopped: the target app exited"])
        // The bound process still running: restarted as usual.
        let (d, dbox) = capturer(answers: [true])
        d.bound = ProcessIdentity.of(ProcessInfo.processInfo.processIdentifier)
        onQueue(d) { d.streamStopped() }
        #expect(dbox.asked == 1 && !d.streamDied)
        d.stop()
    }
}
