import AppKit
import os
import TactCore

/// Which haptic engine plays the ticks.
enum HapticEngineKind: String, CaseIterable, Sendable {
    /// Public NSHapticFeedbackManager (needs a main-thread hop).
    case system
    /// Private MTActuator from MultitouchSupport: drives the trackpad's motor
    /// directly from the touch thread. Often crisper.
    case actuator

    var label: String { self == .system ? "System" : "Trackpad motor" }
}

/// Plays level ticks. Called from the multitouch thread. Ticks closer together
/// than `minInterval` are dropped, so fast slides don't turn into a buzz.
final class Haptics: @unchecked Sendable {
    static let minInterval: Double = 0.025

    private struct Config { var enabled = true; var engine: HapticEngineKind = .system }
    private let config = OSAllocatedUnfairLock(initialState: Config())
    private let lastTick = OSAllocatedUnfairLock<Double>(initialState: 0)
    private let actuator = MTActuatorBridge()

    var isActuatorAvailable: Bool { actuator != nil }

    func configure(enabled: Bool, engine: HapticEngineKind) {
        config.withLock { $0 = Config(enabled: enabled, engine: engine) }
    }

    func play(_ tick: LevelStepper.Tick, deviceID: UInt64) {
        guard tick != .none else { return }
        let cfg = config.withLock { $0 }
        guard cfg.enabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // Boundary ticks always play; regular ticks are rate-limited.
        let allowed = lastTick.withLock { last -> Bool in
            if tick == .step && now - last < Self.minInterval { return false }
            last = now
            return true
        }
        guard allowed else { return }

        if cfg.engine == .actuator, let actuator, actuator.actuate(tick, deviceID: deviceID) { return }
        // System engine (or fallback if the actuator failed).
        DispatchQueue.main.async {
            let performer = NSHapticFeedbackManager.defaultPerformer
            switch tick {
            case .boundary:
                // A distinct double knock at 0% and 100%.
                performer.perform(.generic, performanceTime: .now)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.07) {
                    performer.perform(.generic, performanceTime: .now)
                }
            default:
                performer.perform(.levelChange, performanceTime: .now)
            }
        }
    }
}

/// Minimal MTActuator wrapper (private MultitouchSupport API).
/// One actuator per trackpad, opened lazily and kept open.
final class MTActuatorBridge: @unchecked Sendable {
    private typealias Create = @convention(c) (UInt64) -> Unmanaged<CFTypeRef>?
    private typealias Open = @convention(c) (CFTypeRef) -> Int32
    private typealias Actuate = @convention(c) (CFTypeRef, Int32, UInt32, Float, Float) -> Int32

    /// Actuation pattern ids understood by the trackpad firmware.
    static let stepPattern: Int32 = 3        // light click
    static let boundaryPattern: Int32 = 6    // strong click

    private let create: Create
    private let open: Open
    private let actuateFn: Actuate
    private let actuators = OSAllocatedUnfairLock<[UInt64: CFTypeRef]>(initialState: [:])

    init?() {
        let fw = PrivateFramework(privateFramework: "MultitouchSupport")
        guard let c = fw.function("MTActuatorCreateFromDeviceID", as: Create.self),
              let o = fw.function("MTActuatorOpen", as: Open.self),
              let a = fw.function("MTActuatorActuate", as: Actuate.self) else { return nil }
        create = c; open = o; actuateFn = a
    }

    /// Returns false if the device has no usable actuator (caller falls back).
    func actuate(_ tick: LevelStepper.Tick, deviceID: UInt64) -> Bool {
        guard let actuator = actuator(for: deviceID) else { return false }
        let pattern = tick == .boundary ? Self.boundaryPattern : Self.stepPattern
        return actuateFn(actuator, pattern, 0, 0, 0) == 0
    }

    private func actuator(for deviceID: UInt64) -> CFTypeRef? {
        actuators.withLock { cache in
            if let a = cache[deviceID] { return a }
            guard let a = create(deviceID)?.takeRetainedValue() else {
                Log.privateAPI.error("MTActuatorCreateFromDeviceID failed for \(deviceID)")
                return nil
            }
            let status = open(a)
            guard status == 0 else {
                Log.privateAPI.error("MTActuatorOpen failed: \(status)")
                return nil
            }
            cache[deviceID] = a
            return a
        }
    }
}
