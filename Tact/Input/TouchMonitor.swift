import Foundation
import os
import TactCore

/// Thread-safe "latest frame" store used by the debug window and onboarding.
/// The multitouch thread writes; the UI reads at screen refresh rate only while
/// a window is visible. Nothing here touches the main thread.
final class TouchMonitor: @unchecked Sendable {
    struct Snapshot {
        var latest: [UInt64: TouchFrame] = [:]
        var totalFrames: Int = 0
        var lastFrameTimestamp: Double = 0
        var framesPerSecond: Double = 0
        var phase: GestureEngine.Phase = .idle
        /// Most recent gesture events (newest last), for the debugger.
        var events: [(time: Double, event: GestureEvent)] = []
    }

    private struct State {
        var snapshot = Snapshot()
        var isRecording = false
        var windowStart: Double = 0
        var windowFrames = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    /// Turn on while a window wants live frames (copies frames, so off by default).
    var isRecording: Bool {
        get { lock.withLock { $0.isRecording } }
        set { lock.withLock { $0.isRecording = newValue; if !newValue { $0.snapshot.latest.removeAll() } } }
    }

    /// Called on the multitouch thread. Returns true for the very first frame
    /// ever received (so the app can say "touches detected" without polling).
    @discardableResult
    func ingest(_ frame: TouchFrame) -> Bool {
        lock.withLock { s in
            let isFirst = s.snapshot.totalFrames == 0
            s.snapshot.totalFrames &+= 1
            s.snapshot.lastFrameTimestamp = frame.timestamp
            s.windowFrames += 1
            if frame.timestamp - s.windowStart >= 0.5 {
                let span = frame.timestamp - s.windowStart
                s.snapshot.framesPerSecond = span < 2 ? Double(s.windowFrames) / span : 0
                s.windowStart = frame.timestamp
                s.windowFrames = 0
            }
            if s.isRecording { s.snapshot.latest[frame.deviceID] = frame }
            return isFirst
        }
    }

    /// Called on the multitouch thread when the engine changes phase (rare).
    func recordPhase(_ phase: GestureEngine.Phase) {
        lock.withLock { $0.snapshot.phase = phase }
    }

    /// Called on the multitouch thread for gesture events (not per-frame slides).
    func recordEvent(_ event: GestureEvent, at time: Double) {
        lock.withLock { s in
            guard s.isRecording else { return }
            s.snapshot.events.append((time, event))
            if s.snapshot.events.count > 14 { s.snapshot.events.removeFirst() }
        }
    }

    func snapshot() -> Snapshot { lock.withLock { $0.snapshot } }
    var totalFrames: Int { lock.withLock { $0.snapshot.totalFrames } }
}
