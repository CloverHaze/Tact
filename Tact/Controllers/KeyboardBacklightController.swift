import Foundation
import os

/// Keyboard backlight through the private CoreBrightness `KeyboardBrightnessClient`
/// class. All calls go through one serial queue (the client talks to a system
/// daemon over XPC). Construction fails cleanly if anything is missing.
final class KeyboardBacklightController: @unchecked Sendable {
    private typealias GetFn = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias SetFn = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool
    private typealias BoolFn = @convention(c) (AnyObject, Selector, UInt64) -> Bool

    private let client: NSObject
    private let keyboardID: UInt64
    private let getFn: GetFn
    private let setFn: SetFn
    private let suppressedFn: BoolFn?
    private let getSel = NSSelectorFromString("brightnessForKeyboard:")
    private let setSel = NSSelectorFromString("setBrightness:forKeyboard:")
    private let suppressedSel = NSSelectorFromString("isBacklightSuppressedOnKeyboard:")

    private let queue = DispatchQueue(label: "com.tact.keyboard", qos: .userInteractive)
    private let pending = OSAllocatedUnfairLock<Float?>(initialState: nil)

    init?() {
        let fw = PrivateFramework(privateFramework: "CoreBrightness")
        guard fw.isLoaded,
              let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else {
            Log.privateAPI.error("KeyboardBrightnessClient not found")
            return nil
        }
        let client = cls.init()
        let idsSel = NSSelectorFromString("copyKeyboardBacklightIDs")
        guard client.responds(to: idsSel), client.responds(to: getSel), client.responds(to: setSel),
              let ids = client.perform(idsSel)?.takeRetainedValue() as? [NSNumber],
              let first = ids.first else {
            Log.privateAPI.error("KeyboardBrightnessClient: no backlit keyboard or API changed")
            return nil
        }
        self.client = client
        self.keyboardID = first.uint64Value
        self.getFn = unsafeBitCast(client.method(for: getSel), to: GetFn.self)
        self.setFn = unsafeBitCast(client.method(for: setSel), to: SetFn.self)
        self.suppressedFn = client.responds(to: suppressedSel)
            ? unsafeBitCast(client.method(for: suppressedSel), to: BoolFn.self) : nil
    }

    func brightness() -> Float {
        queue.sync { getFn(client, getSel, keyboardID) }
    }

    /// True when macOS has turned the backlight off (e.g. bright room or idle).
    func isSuppressed() -> Bool {
        queue.sync { suppressedFn?(client, suppressedSel, keyboardID) ?? false }
    }

    /// Request a new level; only the latest request is applied.
    func setBrightness(_ value: Float) {
        let v = min(max(value, 0), 1)
        let schedule = pending.withLock { p -> Bool in
            let wasEmpty = p == nil
            p = v
            return wasEmpty
        }
        guard schedule else { return }
        queue.async { [self] in
            guard let v = pending.withLock({ p -> Float? in defer { p = nil }; return p }) else { return }
            if !setFn(client, setSel, v, keyboardID) {
                Log.privateAPI.error("setBrightness:forKeyboard: returned NO")
            }
        }
    }
}
