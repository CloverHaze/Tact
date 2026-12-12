import CoreGraphics
import Foundation
import TactCore
import os

/// Converts scroll events and single-finger slides into selection steps. Only
/// the currently open overlay receives input, and updates are batched to main.
final class SwitcherInput: @unchecked Sendable {
    enum Event {
        case move(steps: Int, deviceID: UInt64?)
        case cancel
    }

    struct Finger: Sendable {
        let deviceID: UInt64
        let id: Int32
        let x: Float
    }

    private struct Session {
        let generation: UInt64
        let bounds: CGRect
        let direction: Int
        var finger: Finger?
        var ignoreFingerUntilLift = false
        var fingerRemainder: Double = 0
        var scrollRemainder: Double = 0
        var steps = 0
        var deviceID: UInt64?
        var scheduled = false
        var cancelled = false
    }

    private struct State {
        var generation: UInt64 = 0
        var session: Session?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    @MainActor var receive: ((Event) -> Void)?

    var isActive: Bool { state.withLock { $0.session != nil } }
    var canCommit: Bool {
        state.withLock { $0.session?.cancelled == false && $0.session?.scheduled == false }
    }

    func open(bounds: CGRect, direction: Int, finger: Finger?) {
        state.withLock { value in
            value.generation += 1
            value.session = Session(generation: value.generation, bounds: bounds, direction: direction, finger: finger)
        }
    }

    func close() { state.withLock { $0.session = nil } }

    /// Returns true if the overlay owns this touch frame.
    func handle(_ frame: TouchFrame) -> Bool {
        let (active, generation) = state.withLock { value -> (Bool, UInt64?) in
            guard var session = value.session else { return (false, nil) }
            guard !session.cancelled else { return (true, nil) }
            defer { value.session = session }
            var contact: Touch?
            for touch in frame.touches where touch.state.isTouching {
                if contact != nil {
                    session.finger = nil
                    session.fingerRemainder = 0
                    session.ignoreFingerUntilLift = true
                    return (true, nil)
                }
                contact = touch
            }
            guard let contact else {
                session.finger = nil
                session.fingerRemainder = 0
                session.ignoreFingerUntilLift = false
                return (true, nil)
            }
            guard !session.ignoreFingerUntilLift else { return (true, nil) }
            let previous = session.finger
            session.finger = Finger(deviceID: frame.deviceID, id: contact.id, x: contact.x)
            guard let previous, previous.id == contact.id, previous.deviceID == frame.deviceID else {
                session.fingerRemainder = 0
                return (true, nil)
            }
            let delta = Double(contact.x - previous.x)
            guard abs(delta) >= 0.001 else { return (true, nil) }
            let stepped = Self.accumulate(delta * Double(session.direction) / 0.07, remainder: &session.fingerRemainder)
            session.steps += stepped
            session.deviceID = frame.deviceID
            return (true, Self.schedule(&session))
        }
        if let generation { post(generation) }
        return active
    }

    func handleScroll(_ event: CGEvent) -> Bool {
        let (active, generation) = state.withLock { value -> (Bool, UInt64?) in
            guard var session = value.session else { return (false, nil) }
            guard !session.cancelled,
                  event.getIntegerValueField(.scrollWheelEventMomentumPhase) == 0 else { return (true, nil) }
            let smooth = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
            let vertical = event.getDoubleValueField(smooth ? .scrollWheelEventPointDeltaAxis1 : .scrollWheelEventDeltaAxis1)
            let horizontal = event.getDoubleValueField(smooth ? .scrollWheelEventPointDeltaAxis2 : .scrollWheelEventDeltaAxis2)
            let delta = abs(vertical) >= abs(horizontal) ? -vertical : -horizontal * Double(session.direction)
            guard delta.isFinite, delta != 0 else { return (true, nil) }
            let scaled = smooth ? delta / 45 : delta
            session.steps += Self.accumulate(scaled, remainder: &session.scrollRemainder)
            let generation = Self.schedule(&session)
            value.session = session
            return (true, generation)
        }
        if let generation { post(generation) }
        return active
    }

    /// Return true for clicks inside the panel so they do not reach the window underneath.
    func handleClick(at position: CGPoint) -> Bool {
        let (inside, generation) = state.withLock { value -> (Bool, UInt64?) in
            guard var session = value.session else { return (false, nil) }
            guard !session.bounds.contains(position) else { return (true, nil) }
            session.cancelled = true
            let generation = Self.schedule(&session)
            value.session = session
            return (false, generation)
        }
        if let generation { post(generation, delay: .milliseconds(0)) }
        return inside
    }

    func handleEscape() -> Bool {
        let (active, generation) = state.withLock { value -> (Bool, UInt64?) in
            guard var session = value.session else { return (false, nil) }
            session.cancelled = true
            let generation = Self.schedule(&session)
            value.session = session
            return (true, generation)
        }
        if let generation { post(generation, delay: .milliseconds(0)) }
        return active
    }

    private static func accumulate(_ delta: Double, remainder: inout Double) -> Int {
        remainder += max(-5, min(5, delta))
        let steps = Int(remainder)
        remainder -= Double(steps)
        return steps
    }

    private static func schedule(_ session: inout Session) -> UInt64? {
        guard !session.scheduled else { return nil }
        session.scheduled = true
        return session.generation
    }

    private func post(_ generation: UInt64, delay: DispatchTimeInterval = .milliseconds(35)) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            let event = state.withLock { value -> Event? in
                guard var session = value.session, session.generation == generation else { return nil }
                let event: Event = session.cancelled ? .cancel : .move(steps: session.steps, deviceID: session.deviceID)
                session.steps = 0
                session.scheduled = false
                value.session = session
                return event
            }
            if let event { receive?(event) }
        }
    }
}
