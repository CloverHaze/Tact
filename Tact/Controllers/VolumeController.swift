import CoreAudio
import AudioToolbox
import os

/// Reads and changes the volume of the current default output device through
/// public CoreAudio. Safe to call from any thread. Writes are coalesced on a
/// private queue, so sliding at 100+ frames a second doesn't flood coreaudiod.
final class VolumeController: @unchecked Sendable {
    enum OutputKind: Sendable, Equatable {
        case speakers, headphones, bluetooth, display, airPlay, usb, other
    }

    struct Snapshot: Sendable, Equatable {
        var deviceID: AudioDeviceID
        var name: String
        var kind: OutputKind
        var volume: Float          // 0...1
        var isMuted: Bool
        var canSetVolume: Bool
        var canMute: Bool
        var monitor: DDCMonitorController.Target? = nil
        var unavailableReason: String? = nil
    }

    private let queue = DispatchQueue(label: "com.tact.volume", qos: .userInteractive)
    private let pendingVolume = OSAllocatedUnfairLock<(value: Float, device: AudioDeviceID)?>(initialState: nil)
    private let monitors: DDCMonitorController

    init(monitors: DDCMonitorController) { self.monitors = monitors }

    // MARK: Reading

    func defaultOutputDevice() -> AudioDeviceID? {
        let id: AudioDeviceID? = Self.get(AudioObjectID(kAudioObjectSystemObject),
                                          kAudioHardwarePropertyDefaultOutputDevice,
                                          scope: kAudioObjectPropertyScopeGlobal, initial: AudioDeviceID(0))
        return (id ?? 0) == 0 ? nil : id
    }

    func snapshot() -> Snapshot? {
        guard let dev = defaultOutputDevice() else { return nil }
        let volumeSel = Self.volumeSelector(for: dev)
        let volume: Float = volumeSel.flatMap { Self.get(dev, $0.selector, element: $0.element, initial: Float32(0)) } ?? 0
        let muted: UInt32 = Self.get(dev, kAudioDevicePropertyMute, initial: UInt32(0)) ?? 0
        var output = Snapshot(
            deviceID: dev,
            name: Self.name(of: dev),
            kind: Self.kind(of: dev),
            volume: volume,
            isMuted: muted != 0,
            canSetVolume: volumeSel.map { Self.isSettable(dev, $0.selector, element: $0.element) } ?? false,
            canMute: Self.isSettable(dev, kAudioDevicePropertyMute))
        if !output.canSetVolume, output.kind == .display {
            switch monitors.audioStatus(named: output.name) {
            case .ready(let target, let level):
                output.monitor = target
                output.volume = level
                output.isMuted = level == 0
                output.canSetVolume = true
                output.canMute = true
            case .checking:
                output.unavailableReason = "Checking monitor volume"
            case .unavailable(let reason):
                output.unavailableReason = reason
            }
        }
        return output
    }

    // MARK: Writing

    /// Request a new volume. Only the latest request is applied.
    func setVolume(_ value: Float, output: Snapshot) {
        guard output.canSetVolume else { return }
        if let monitor = output.monitor {
            guard defaultOutputDevice() == output.deviceID else { return }
            monitors.set(value, for: monitor)
            return
        }
        let v = min(max(value, 0), 1)
        let schedule = pendingVolume.withLock { pending -> Bool in
            let wasEmpty = pending == nil
            pending = (v, output.deviceID)
            return wasEmpty
        }
        guard schedule else { return }
        queue.async { [self] in
            guard let req = pendingVolume.withLock({ p -> (value: Float, device: AudioDeviceID)? in
                defer { p = nil }; return p
            }) else { return }
            guard let sel = Self.volumeSelector(for: req.device) else { return }
            var value = Float32(req.value)
            if sel.selector == kAudioDevicePropertyVolumeScalar && sel.element != kAudioObjectPropertyElementMain {
                // No main control: set the left and right channels individually.
                for ch: UInt32 in [1, 2] { Self.set(req.device, kAudioDevicePropertyVolumeScalar, element: ch, value: &value) }
            } else {
                Self.set(req.device, sel.selector, element: sel.element, value: &value)
            }
        }
    }

    func setMuted(_ muted: Bool, output: Snapshot) {
        guard output.canMute else { return }
        if let monitor = output.monitor {
            guard defaultOutputDevice() == output.deviceID else { return }
            monitors.setMuted(muted, for: monitor)
            return
        }
        queue.async {
            var v: UInt32 = muted ? 1 : 0
            Self.set(output.deviceID, kAudioDevicePropertyMute, value: &v)
        }
    }

    // MARK: CoreAudio helpers

    /// The best volume control a device offers: the "virtual main" volume
    /// (what the menu bar slider uses), else a main scalar, else channel 1.
    private static func volumeSelector(for dev: AudioDeviceID) -> (selector: AudioObjectPropertySelector, element: UInt32)? {
        let candidates: [(AudioObjectPropertySelector, UInt32)] = [
            (kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyVolumeScalar, 1),
        ]
        for (sel, el) in candidates {
            var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioDevicePropertyScopeOutput, mElement: el)
            if AudioObjectHasProperty(dev, &addr) { return (sel, el) }
        }
        return nil
    }

    private static func kind(of dev: AudioDeviceID) -> OutputKind {
        let transport: UInt32 = get(dev, kAudioDevicePropertyTransportType,
                                    scope: kAudioObjectPropertyScopeGlobal, initial: UInt32(0)) ?? 0
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn:
            // Built-in output switches between speakers and the headphone jack.
            let source: UInt32 = get(dev, kAudioDevicePropertyDataSource, initial: UInt32(0)) ?? 0
            return source == fourCC("hdpn") ? .headphones : .speakers
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return .bluetooth
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return .display
        case kAudioDeviceTransportTypeAirPlay: return .airPlay
        case kAudioDeviceTransportTypeUSB: return .usb
        default: return .other
        }
    }

    private static func name(of dev: AudioDeviceID) -> String {
        let ref: Unmanaged<CFString>?? = get(dev, kAudioObjectPropertyName,
                                             scope: kAudioObjectPropertyScopeGlobal, initial: Unmanaged<CFString>?.none)
        return (ref ?? nil)?.takeRetainedValue() as String? ?? "Output"
    }

    private static func fourCC(_ s: String) -> UInt32 {
        s.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private static func get<T>(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector,
                               scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput,
                               element: UInt32 = kAudioObjectPropertyElementMain, initial: T) -> T? {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        guard AudioObjectHasProperty(obj, &addr) else { return nil }
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, $0)
        }
        return status == noErr ? value : nil
    }

    private static func isSettable(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                   element: UInt32 = kAudioObjectPropertyElementMain) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
        guard AudioObjectHasProperty(obj, &addr) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(obj, &addr, &settable) == noErr && settable.boolValue
    }

    @discardableResult
    private static func set<T>(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector,
                               element: UInt32 = kAudioObjectPropertyElementMain, value: inout T) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
        let status = withUnsafePointer(to: &value) {
            AudioObjectSetPropertyData(obj, &addr, 0, nil, UInt32(MemoryLayout<T>.size), $0)
        }
        if status != noErr { Log.app.error("CoreAudio set \(selector) failed: \(status)") }
        return status == noErr
    }
}
