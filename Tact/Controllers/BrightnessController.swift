import CoreGraphics
import Foundation
import os

/// Which display a brightness slide applies to, and whether we can drive it.
struct BrightnessTarget: Sendable, Equatable {
    var displayID: CGDirectDisplayID
    var isBuiltIn: Bool
    var level: Float
    var isSupported: Bool
    var monitor: DDCMonitorController.Target? = nil
    var unavailableReason: String? = nil
}

/// Built-in display brightness through the private DisplayServices framework.
/// Construction fails cleanly if the framework or its functions are missing.
final class DisplayServicesBackend: @unchecked Sendable {
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias Can = @convention(c) (CGDirectDisplayID) -> Bool

    private let getFn: Get
    private let setFn: Set
    private let canFn: Can?

    init?() {
        let fw = PrivateFramework(privateFramework: "DisplayServices")
        guard let g = fw.function("DisplayServicesGetBrightness", as: Get.self),
              let s = fw.function("DisplayServicesSetBrightness", as: Set.self) else { return nil }
        getFn = g
        setFn = s
        canFn = fw.function("DisplayServicesCanChangeBrightness", as: Can.self)
    }

    func canControl(_ display: CGDirectDisplayID) -> Bool { canFn?(display) ?? true }

    func brightness(_ display: CGDirectDisplayID) -> Float? {
        var value: Float = 0
        return getFn(display, &value) == 0 ? value : nil
    }

    func setBrightness(_ value: Float, _ display: CGDirectDisplayID) {
        let status = setFn(display, value)
        if status != 0 { Log.privateAPI.error("DisplayServicesSetBrightness failed: \(status)") }
    }
}

/// Routes brightness to the display under the cursor.
final class BrightnessController: @unchecked Sendable {
    private let builtIn = DisplayServicesBackend()
    private let monitors: DDCMonitorController
    private let queue = DispatchQueue(label: "com.tact.brightness", qos: .userInteractive)
    private let pending = OSAllocatedUnfairLock<(value: Float, display: CGDirectDisplayID)?>(initialState: nil)

    init(monitors: DDCMonitorController) { self.monitors = monitors }

    var isAvailable: Bool { builtIn != nil || monitors.isAvailable }

    /// The display containing the mouse pointer.
    static func displayUnderCursor() -> CGDirectDisplayID {
        let point = CGEvent(source: nil)?.location ?? .zero
        return display(at: point)
    }

    static func display(at point: CGPoint) -> CGDirectDisplayID {
        var id: CGDirectDisplayID = 0
        var count: UInt32 = 0
        if CGGetDisplaysWithPoint(point, 1, &id, &count) == .success, count > 0 { return id }
        return CGMainDisplayID()
    }

    func target(for display: CGDirectDisplayID = displayUnderCursor()) -> BrightnessTarget {
        let isBuiltIn = CGDisplayIsBuiltin(display) != 0
        if isBuiltIn, let backend = builtIn, backend.canControl(display), let level = backend.brightness(display) {
            return BrightnessTarget(displayID: display, isBuiltIn: true, level: level, isSupported: true)
        }
        if !isBuiltIn {
            switch monitors.status(for: display, feature: .brightness) {
            case .ready(let target, let level):
                return BrightnessTarget(displayID: display, isBuiltIn: false, level: level, isSupported: true, monitor: target)
            case .checking:
                return BrightnessTarget(displayID: display, isBuiltIn: false, level: 0, isSupported: false,
                                        unavailableReason: "Checking monitor brightness")
            case .unavailable(let reason):
                return BrightnessTarget(displayID: display, isBuiltIn: false, level: 0, isSupported: false,
                                        unavailableReason: reason)
            }
        }
        return BrightnessTarget(displayID: display, isBuiltIn: true, level: 0, isSupported: false,
                                unavailableReason: "Brightness unavailable")
    }

    /// Request a new level; only the latest request is applied.
    func setBrightness(_ value: Float, target: BrightnessTarget) {
        guard target.isSupported else { return }
        if let monitor = target.monitor {
            monitors.set(value, for: monitor)
            return
        }
        guard target.isBuiltIn else { return }
        let v = min(max(value, 0), 1)
        let schedule = pending.withLock { p -> Bool in
            let wasEmpty = p == nil
            p = (v, target.displayID)
            return wasEmpty
        }
        guard schedule else { return }
        queue.async { [self] in
            guard let req = pending.withLock({ p -> (value: Float, display: CGDirectDisplayID)? in
                defer { p = nil }; return p
            }) else { return }
            builtIn?.setBrightness(req.value, req.display)
        }
    }
}
