import CoreGraphics
import Foundation
import os
import TactCore
import IOKit.hidsystem

/// What an edge controls.
enum EdgeFunction: Sendable {
    case volume, brightness, keyboardBacklight, appSwitcher
}

/// Runs on the multitouch thread: feeds frames to one GestureEngine per
/// trackpad and turns the resulting events into actions (levels, OSD, haptic
/// ticks, frozen cursor, event suppression).
final class GestureCoordinator: @unchecked Sendable {
    enum SwitcherGesture: Sendable {
        case open(deviceID: UInt64, direction: Int, finger: SwitcherInput.Finger?)
    }
    struct Options: Sendable, Equatable {
        var config = GestureConfig()
        var isEnabled = true
        var stepSize: StepSize = .smooth
        var volumeEdge: TrackpadEdge = .right
        var frozenCursor = true
        var fineControl = false
        var extras = GestureExtras()
    }

    private struct Shared {
        var aspects: [UInt64: Float] = [:]
        var version = 0
    }

    /// What the current slide is driving.
    private enum Target {
        case volume(VolumeController.Snapshot)
        case brightness(BrightnessTarget)
        case keyboard

        var presetIdentity: PresetIdentity {
            switch self {
            case .volume(let output): .sound(output.deviceID, monitor: output.monitor)
            case .brightness(let display): .display(display.displayID, monitor: display.monitor)
            case .keyboard: .keyboard
            }
        }
    }

    private enum PresetIdentity: Hashable {
        case sound(UInt32, monitor: DDCMonitorController.Target?)
        case display(CGDirectDisplayID, monitor: DDCMonitorController.Target?)
        case keyboard
    }

    private let shared = OSAllocatedUnfairLock(initialState: Shared())
    /// Serializes frame handling in case devices call back on different threads.
    private let frameLock = NSLock()

    // State below is only touched while holding `frameLock`.
    private var engines: [UInt64: (engine: GestureEngine, version: Int)] = [:]
    private var options = Options()
    private var contactsWhilePaused: Set<UInt64> = []
    private var currentDevice: UInt64 = 0
    private var currentAspect: Float = 1.6
    private var savedCursor: CGPoint?
    private var cursorFrozen = false
    private var bottomOpenRequested = false
    private var active: (target: Target, stepper: LevelStepper)?
    private var presets = PresetCycle<PresetIdentity>()

    private let volume: VolumeController
    private let brightness: BrightnessController
    private let keyboard: KeyboardBacklightController?
    private let haptics: Haptics
    private let osd: OSDBridge
    private let suppressor: EventSuppressor
    private let monitor: TouchMonitor
    private let switcherInput: SwitcherInput
    private let switchApp: @Sendable (SwitcherGesture) -> Void

    init(volume: VolumeController, brightness: BrightnessController, keyboard: KeyboardBacklightController?,
         haptics: Haptics, osd: OSDBridge, suppressor: EventSuppressor, monitor: TouchMonitor,
         switcherInput: SwitcherInput, switchApp: @escaping @Sendable (SwitcherGesture) -> Void) {
        self.volume = volume
        self.brightness = brightness
        self.keyboard = keyboard
        self.haptics = haptics
        self.osd = osd
        self.suppressor = suppressor
        self.monitor = monitor
        self.switcherInput = switcherInput
        self.switchApp = switchApp
    }

    // MARK: Configuration (any thread)

    func update(_ options: Options) {
        frameLock.lock(); defer { frameLock.unlock() }
        guard options != self.options else { return }
        for id in engines.keys {
            engines[id]?.engine.cancelUntilLift { handle($0, now: 0) }
        }
        if options.extras.volume != self.options.extras.volume ||
            options.extras.brightness != self.options.extras.brightness ||
            options.extras.keyboard != self.options.extras.keyboard {
            presets.clear()
        }
        self.options = options
        shared.withLock { $0.version += 1 }
    }

    func setDevices(_ devices: [TouchDeviceInfo]) {
        shared.withLock { s in
            s.aspects = Dictionary(uniqueKeysWithValues: devices.map { ($0.id, Float($0.aspectRatio)) })
            s.version += 1
        }
    }

    /// End any gesture in progress (feature switched off, sleep, quit).
    func resetAll() {
        frameLock.lock(); defer { frameLock.unlock() }
        for id in engines.keys {
            engines[id]!.engine.reset { handle($0, now: 0) }
        }
        contactsWhilePaused.removeAll()
        unfreezeCursor()
    }

    // MARK: Frames (multitouch thread)

    func handle(_ frame: TouchFrame) {
        frameLock.lock(); defer { frameLock.unlock() }
        let isSwitcherFrame = switcherInput.handle(frame)
        if isSwitcherFrame {
            engines[frame.deviceID]?.engine.cancelUntilLift { handle($0, now: frame.timestamp) }
        }
        if !options.isEnabled || isSwitcherFrame {
            if frame.contactCount == 0 {
                contactsWhilePaused.remove(frame.deviceID)
                engines[frame.deviceID]?.engine.reset()
            } else {
                contactsWhilePaused.insert(frame.deviceID)
            }
            return
        }
        if contactsWhilePaused.contains(frame.deviceID) {
            if frame.contactCount == 0 {
                contactsWhilePaused.remove(frame.deviceID)
                engines[frame.deviceID]?.engine.reset()
            }
            return
        }
        let version = shared.withLock { $0.version }
        var entry = engines[frame.deviceID] ?? (GestureEngine(), -1)
        if entry.version != version {
            // Settings changed: rebuild the config (cheap, and rare).
            let aspect = shared.withLock { $0.aspects[frame.deviceID] }
            var c = options.config
            if let aspect { c.aspectRatio = aspect }
            entry.engine.config = c
            entry.version = version
        }
        currentDevice = frame.deviceID
        currentAspect = entry.engine.config.aspectRatio
        let phaseBefore = entry.engine.phase
        let canStart = phaseBefore != .idle || frame.contactCount == 0 || activationAllowed()
        entry.engine.process(frame, buttonDown: suppressor.isButtonDown, canStart: canStart) { event in
            handle(event, now: frame.timestamp, frame: frame)
        }
        if entry.engine.phase != phaseBefore { monitor.recordPhase(entry.engine.phase) }
        engines[frame.deviceID] = entry
    }

    // MARK: Events → actions

    private func activationAllowed() -> Bool {
        let key = options.extras.activationKey
        guard key != .none else { return true }
        let flags = CGEventSource.flagsState(.combinedSessionState)
        return key.allows(functionHeld: flags.contains(.maskSecondaryFn),
                          leftOptionHeld: flags.rawValue & UInt64(NX_DEVICELALTKEYMASK) != 0)
    }

    private func function(for edge: TrackpadEdge) -> EdgeFunction {
        switch edge {
        case .right, .left: edge == options.volumeEdge ? .volume : .brightness
        case .top: .keyboardBacklight
        case .bottom: .appSwitcher
        }
    }

    private func handle(_ event: GestureEvent, now: Double, frame: TouchFrame? = nil) {
        if case .slide = event {} else { monitor.recordEvent(event, at: now) }

        switch event {
        case .armed:
            // Remember where the pointer was, so the frozen cursor can snap back
            // to it (the pointer drifts a little before a slide engages).
            savedCursor = CGEvent(source: nil)?.location

        case .slideBegan(let edge):
            if edge == .bottom {
                bottomOpenRequested = false
                return
            }
            begin(function(for: edge))
            if active != nil { freezeCursor() }

        case .slide(let edge, let delta):
            if edge == .bottom {
                guard !bottomOpenRequested else { return }
                bottomOpenRequested = true
                let finger = frame?.touches.first(where: { $0.state.isTouching }).map {
                    SwitcherInput.Finger(deviceID: currentDevice, id: $0.id, x: $0.x)
                }
                switchApp(.open(deviceID: currentDevice, direction: delta < 0 ? -1 : 1, finger: finger))
                return
            }
            // Same physical distance = same change on every edge: x deltas are a
            // fraction of the (wider) trackpad width, so scale them up.
            let physical = edge.isSide ? delta : delta * currentAspect
            guard active != nil else { return }
            let shiftHeld = !options.fineControl && options.extras.shiftFineControl &&
                CGEventSource.flagsState(.combinedSessionState).contains(.maskShift)
            let gain = options.extras.gain(fineControl: options.fineControl, shiftHeld: shiftHeld)
            adjust(by: physical * gain)

        case .slideEnded:
            active = nil
            unfreezeCursor()

        case .tap(let edge):
            // Tap-to-click will send a click for this tap: don't let it through.
            if edge == .bottom {
                suppressor.swallowClicks(for: 0.12, near: CGEvent(source: nil)?.location)
            } else {
                suppressor.swallowClicks(for: 0.35)
            }

        case .doubleTap(let edge):
            if edge == .bottom {
                switchApp(.open(deviceID: currentDevice, direction: 1, finger: nil))
            } else {
                applyPreset(function(for: edge))
            }

        }
    }

    // MARK: Levels

    private func begin(_ fn: EdgeFunction) {
        active = nil
        guard let (target, level) = currentLevel(for: fn) else { return }
        active = (target, LevelStepper(start: level.value, step: options.stepSize))
        osd.post(content(for: target, level: level.value))
    }

    private func currentLevel(for fn: EdgeFunction) -> (Target, PresetLevel)? {
        switch fn {
        case .volume:
            guard let snap = volume.snapshot() else {
                osd.post(OSDContent(icon: "speaker.slash.fill", level: 0, caption: "No sound output"))
                return nil
            }
            guard snap.canSetVolume else {
                osd.post(OSDContent(icon: Self.volumeIcon(snap.kind, level: 1, muted: false), level: 0,
                                    caption: snap.unavailableReason ?? "\(snap.name) has no volume control"))
                return nil
            }
            return (.volume(snap), PresetLevel(value: snap.volume, muted: snap.isMuted))

        case .brightness:
            let display = (options.frozenCursor ? savedCursor.map(BrightnessController.display(at:)) : nil)
                ?? BrightnessController.displayUnderCursor()
            let t = brightness.target(for: display)
            guard t.isSupported else {
                osd.post(OSDContent(icon: "sun.max.fill", level: 0,
                                    caption: t.unavailableReason ?? "Brightness unavailable"))
                return nil
            }
            return (.brightness(t), PresetLevel(value: t.level))

        case .keyboardBacklight:
            guard let keyboard else {
                osd.post(OSDContent(icon: "light.max", level: 0, caption: "Keyboard backlight unavailable"))
                return nil
            }
            return (.keyboard, PresetLevel(value: keyboard.brightness()))

        case .appSwitcher:
            return nil
        }
    }

    private func applyPreset(_ function: EdgeFunction) {
        let preset: TapPreset
        switch function {
        case .volume: preset = options.extras.volume
        case .brightness: preset = options.extras.brightness
        case .keyboardBacklight: preset = options.extras.keyboard
        case .appSwitcher: return
        }
        if function == .volume, preset.action == .mute {
            toggleMute()
            return
        }
        guard let value = preset.level, let (target, current) = currentLevel(for: function) else { return }
        let next = presets.next(for: target.presetIdentity, current: current, preset: value)
        let displayedTarget: Target
        switch target {
        case .volume(var output):
            volume.setVolume(next.value, output: output)
            if output.monitor == nil, output.isMuted != next.muted {
                volume.setMuted(next.muted, output: output)
            }
            output.isMuted = output.monitor == nil ? next.muted && output.canMute : next.value == 0
            displayedTarget = .volume(output)
        case .brightness(let display):
            brightness.setBrightness(next.value, target: display)
            displayedTarget = target
        case .keyboard:
            keyboard?.setBrightness(next.value)
            displayedTarget = target
        }
        haptics.play(.step, deviceID: currentDevice)
        osd.post(content(for: displayedTarget, level: next.value))
    }

    private func adjust(by delta: Float) {
        guard var a = active else { return }
        let before = a.stepper.value
        let tick = a.stepper.apply(delta: delta)
        let level = a.stepper.value
        guard level != before else { return }

        switch a.target {
        case .volume(var snap):
            if snap.isMuted && delta > 0 {
                // Turning the volume up unmutes, like the volume keys.
                if snap.monitor == nil { volume.setMuted(false, output: snap) }
                snap.isMuted = false
                a.target = .volume(snap)
            }
            volume.setVolume(level, output: snap)
        case .brightness(let target):
            brightness.setBrightness(level, target: target)
        case .keyboard:
            keyboard?.setBrightness(level)
        }
        haptics.play(tick, deviceID: currentDevice)
        active = a
        osd.post(content(for: a.target, level: level))
    }

    private func toggleMute() {
        guard let snap = volume.snapshot() else { return }
        guard snap.canMute else {
            osd.post(OSDContent(icon: "speaker.slash.fill", level: 0, caption: "\(snap.name) can't be muted"))
            return
        }
        var s = snap
        s.isMuted.toggle()
        volume.setMuted(s.isMuted, output: snap)
        haptics.play(.step, deviceID: currentDevice)
        let level = snap.monitor == nil ? snap.volume : volume.snapshot()?.volume ?? snap.volume
        osd.post(content(for: .volume(s), level: level))
    }

    // MARK: OSD content

    private func content(for target: Target, level: Float) -> OSDContent {
        switch target {
        case .volume(let snap):
            return OSDContent(icon: Self.volumeIcon(snap.kind, level: level, muted: snap.isMuted),
                              level: Double(level), dimmed: snap.isMuted)
        case .brightness:
            return OSDContent(icon: level < 0.5 ? "sun.min.fill" : "sun.max.fill", level: Double(level))
        case .keyboard:
            return OSDContent(icon: level < 0.5 ? "light.min" : "light.max", level: Double(level))
        }
    }

    static func volumeIcon(_ kind: VolumeController.OutputKind, level: Float, muted: Bool) -> String {
        if muted || level <= 0 { return "speaker.slash.fill" }
        switch kind {
        case .headphones, .bluetooth: return "headphones"
        case .airPlay: return "airplayaudio"
        case .display: return "tv"
        default:
            return level < 0.34 ? "speaker.wave.1.fill" : level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
        }
    }

    // MARK: Frozen cursor + suppression

    private func freezeCursor() {
        guard suppressor.isInstalled, !cursorFrozen else { return }
        suppressor.setGestureSuppression(true, freezePointer: options.frozenCursor)
        guard options.frozenCursor else { return }
        if let savedCursor { CGWarpMouseCursorPosition(savedCursor) }
        CGAssociateMouseAndMouseCursorPosition(0)
        cursorFrozen = true
    }

    private func unfreezeCursor() {
        suppressor.setGestureSuppression(false, freezePointer: false)
        guard cursorFrozen else { return }
        CGAssociateMouseAndMouseCursorPosition(1)
        cursorFrozen = false
    }
}
