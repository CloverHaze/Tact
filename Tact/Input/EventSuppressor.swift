import CoreGraphics
import Foundation
import os

/// A CGEventTap that can swallow the system's own pointer, scroll and gesture
/// events while an edge gesture is active, and the click that tap-to-click
/// produces after a tap in an edge zone. Requires Accessibility.
///
/// It runs on its own thread so a busy main thread can never delay your
/// pointer. When nothing is suppressed, every event passes straight through.
final class EventSuppressor: @unchecked Sendable {
    private struct State {
        var suppressGestureEvents = false
        var suppressPointer = false
        var swallowClicksUntil: UInt64 = 0   // DispatchTime nanoseconds
        var swallowClickNear: CGPoint?
        var swallowingClick = false          // swallow the mouse-up that follows
        var swallowingEscape = false
        var swallowingSwitcherMomentum = false
        var buttonDown = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let switcher: SwitcherInput
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?
    private var thread: Thread?

    var isInstalled: Bool { tap != nil }

    init(switcher: SwitcherInput) { self.switcher = switcher }

    func setGestureSuppression(_ on: Bool, freezePointer: Bool) {
        state.withLock {
            $0.suppressGestureEvents = on
            $0.suppressPointer = on && freezePointer
        }
    }

    /// Drop clicks that arrive in the next `seconds` (tap-to-click after an edge tap).
    func swallowClicks(for seconds: Double, near position: CGPoint? = nil) {
        let until = DispatchTime.now().uptimeNanoseconds + UInt64(seconds * 1e9)
        state.withLock {
            $0.swallowClicksUntil = until
            $0.swallowClickNear = position
        }
    }

    /// A mouse button is physically held (so a slide is really a drag).
    var isButtonDown: Bool { state.withLock { $0.buttonDown } }

    // MARK: Install / remove (main thread)

    @discardableResult
    func install() -> Bool {
        guard tap == nil else { return true }
        let types: [UInt32] = [
            CGEventType.mouseMoved.rawValue, CGEventType.leftMouseDragged.rawValue,
            CGEventType.rightMouseDragged.rawValue, CGEventType.otherMouseDragged.rawValue,
            CGEventType.scrollWheel.rawValue,
            CGEventType.leftMouseDown.rawValue, CGEventType.leftMouseUp.rawValue,
            CGEventType.rightMouseDown.rawValue, CGEventType.rightMouseUp.rawValue,
            CGEventType.otherMouseDown.rawValue, CGEventType.otherMouseUp.rawValue,
            CGEventType.keyDown.rawValue, CGEventType.keyUp.rawValue,
            18, 19, 20, 29, 30, 31, 32, 34,   // rotate, begin/end gesture, gesture, magnify, swipe, smart magnify, pressure
        ]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1)) }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask,
                                          callback: eventTapCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            Log.app.error("Could not create event tap (Accessibility not granted?)")
            return false
        }
        self.tap = tap
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            self?.runLoop = CFRunLoopGetCurrent()
            CGEvent.tapEnable(tap: tap, enable: true)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "Tact.EventTap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        self.thread = thread
        Log.app.info("Event tap installed")
        return true
    }

    func uninstall() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        CFMachPortInvalidate(tap)
        if let runLoop { CFRunLoopStop(runLoop) }
        self.tap = nil
        runLoop = nil
        thread = nil
        state.withLock { $0 = State() }
        Log.app.info("Event tap removed")
    }

    // MARK: Callback (event-tap thread)

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS turns taps off if they're ever slow; turn it back on.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            Log.app.info("Event tap was disabled by the system; re-enabled")
            return Unmanaged.passUnretained(event)

        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            // Handle edge tap-to-click first. Its second tap can arrive after
            // the switcher appears and must not be mistaken for an outside click.
            let swallow = state.withLock { s -> Bool in
                let withinTap = s.swallowClickNear.map {
                    abs($0.x - event.location.x) <= 10 && abs($0.y - event.location.y) <= 10
                } ?? true
                if withinTap, DispatchTime.now().uptimeNanoseconds < s.swallowClicksUntil {
                    s.swallowingClick = true
                    s.swallowClicksUntil = 0
                    return true
                }
                s.buttonDown = true
                return false
            }
            if swallow { return nil }
            if switcher.handleClick(at: event.location) {
                state.withLock { $0.swallowingClick = true; $0.buttonDown = false }
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            let swallow = state.withLock { s -> Bool in
                if s.swallowingClick { s.swallowingClick = false; return true }
                s.buttonDown = false
                return false
            }
            return swallow ? nil : Unmanaged.passUnretained(event)

        case .keyDown:
            if event.getIntegerValueField(.keyboardEventKeycode) == 53 {
                let alreadySwallowed = state.withLock { $0.swallowingEscape }
                if alreadySwallowed || switcher.handleEscape() {
                    state.withLock { $0.swallowingEscape = true }
                    return nil
                }
            }
            return Unmanaged.passUnretained(event)

        case .keyUp:
            if event.getIntegerValueField(.keyboardEventKeycode) == 53 {
                let swallow = state.withLock { s in
                    defer { s.swallowingEscape = false }
                    return s.swallowingEscape
                }
                if swallow { return nil }
            }
            return Unmanaged.passUnretained(event)

        case .scrollWheel:
            if switcher.handleScroll(event) {
                state.withLock { $0.swallowingSwitcherMomentum = true }
                return nil
            }
            let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0
            let swallow = state.withLock { s in
                if !momentum { s.swallowingSwitcherMomentum = false }
                return s.suppressGestureEvents || s.swallowingSwitcherMomentum
            }
            return swallow ? nil : Unmanaged.passUnretained(event)

        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            let suppress = state.withLock { $0.suppressPointer }
            return suppress ? nil : Unmanaged.passUnretained(event)
        default:
            let suppress = state.withLock { $0.suppressGestureEvents }
            return suppress ? nil : Unmanaged.passUnretained(event)
        }
    }
}

private let eventTapCallback: CGEventTapCallBack = { _, type, event, refcon in
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<EventSuppressor>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
}
