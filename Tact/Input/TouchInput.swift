import AppKit
import IOKit
import TactCore

/// Describes one connected trackpad.
struct TouchDeviceInfo: Identifiable, Hashable, Sendable {
    let id: UInt64
    let isBuiltIn: Bool
    /// Physical surface size in millimetres (0 if unknown).
    let widthMM: Double
    let heightMM: Double
    let familyID: Int32

    var name: String { isBuiltIn ? "Built-in Trackpad" : "Magic Trackpad" }
    var aspectRatio: Double { (widthMM > 0 && heightMM > 0) ? widthMM / heightMM : 1.6 }
}

/// Anything that produces touch frames. The app talks to this protocol so the
/// private-API implementation can be swapped (or faked in previews/tests).
protocol TouchInputSource: AnyObject {
    var isAvailable: Bool { get }
    var unavailableReason: String? { get }
    var devices: [TouchDeviceInfo] { get }
    func start()
    func stop()
}

/// MultitouchSupport-backed touch input.
///
/// Threading: frames arrive on a private MultitouchSupport thread, roughly
/// 90–125 times a second while a finger is down and not at all when idle. The
/// `frameHandler` is called on that thread. It must be quick and must not
/// hop to the main thread on every frame.
final class TouchInput: TouchInputSource {
    /// Called on the multitouch thread for every frame of every device.
    private let frameHandler: @Sendable (TouchFrame) -> Void
    /// Called on the main thread when the device list changes.
    var onDevicesChanged: (([TouchDeviceInfo]) -> Void)?

    private let bridge: MultitouchBridge?
    private(set) var devices: [TouchDeviceInfo] = []
    private var running: [(ref: MTDeviceRef, context: DeviceContext)] = []
    private var deviceList: CFArray?              // keeps device refs alive
    /// Contexts are never freed: a late callback after stopping a device must
    /// never see a dangling pointer. Each one is a few hundred bytes and only
    /// replaced when trackpads are plugged in or out.
    private var retiredContexts: [DeviceContext] = []

    private var notifyPort: IONotificationPortRef?
    private var addedIterator: io_iterator_t = 0
    private var removedIterator: io_iterator_t = 0
    private var restartWork: DispatchWorkItem?
    private var wakeObserver: NSObjectProtocol?
    private(set) var isStarted = false

    init(frameHandler: @escaping @Sendable (TouchFrame) -> Void) {
        self.frameHandler = frameHandler
        self.bridge = MultitouchBridge()
    }

    var isAvailable: Bool { bridge != nil }
    var unavailableReason: String? { bridge == nil ? (MultitouchBridge.lastFailureReason ?? "Unavailable") : nil }

    // MARK: Lifecycle

    func start() {
        guard let bridge, !isStarted else { return }
        isStarted = true
        startDevices(bridge)
        watchForHotplug()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Log.touch.info("System woke, restarting touch devices")
            self?.scheduleRestart(after: 1.0)
        }
    }

    func stop() {
        guard let bridge, isStarted else { return }
        isStarted = false
        stopDevices(bridge)
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        stopWatchingHotplug()
    }

    private func startDevices(_ bridge: MultitouchBridge) {
        guard let list = bridge.createList()?.takeRetainedValue() else {
            Log.touch.error("MTDeviceCreateList returned nil")
            updateDevices([])
            return
        }
        deviceList = list
        var infos: [TouchDeviceInfo] = []
        for i in 0..<CFArrayGetCount(list) {
            guard let raw = CFArrayGetValueAtIndex(list, i) else { continue }
            let ref = MTDeviceRef(mutating: raw)
            var id: UInt64 = 0
            _ = bridge.getDeviceID(ref, &id)
            var w: Int32 = 0, h: Int32 = 0
            _ = bridge.getDimensions?(ref, &w, &h)
            var family: Int32 = -1
            _ = bridge.getFamilyID?(ref, &family)
            let info = TouchDeviceInfo(id: id, isBuiltIn: bridge.isBuiltIn(ref),
                                       widthMM: Double(w) / 100, heightMM: Double(h) / 100,
                                       familyID: family)
            // Skip the Touch Bar (on Macs that have one): a long thin strip, not a trackpad.
            // (MTDeviceIsOpaqueSurface can't be used for this: it reports false for the
            // built-in trackpad on macOS 27.)
            if info.heightMM > 0, info.widthMM / info.heightMM > 6 {
                Log.touch.info("Skipping non-trackpad surface id=\(id) \(info.widthMM)x\(info.heightMM)mm")
                continue
            }

            let context = DeviceContext(deviceID: id, handler: frameHandler)
            bridge.register(ref, contactFrameCallback, Unmanaged.passUnretained(context).toOpaque())
            let status = bridge.start(ref, 0)
            Log.touch.info("Started \(info.name, privacy: .public) id=\(id) \(info.widthMM)x\(info.heightMM)mm family=\(family) status=\(status)")
            running.append((ref, context))
            infos.append(info)
        }
        updateDevices(infos)
    }

    private func stopDevices(_ bridge: MultitouchBridge) {
        for (ref, context) in running {
            bridge.unregister(ref, contactFrameCallback)
            _ = bridge.stop(ref)
            retiredContexts.append(context)
        }
        running.removeAll()
        deviceList = nil
        updateDevices([])
    }

    private func updateDevices(_ infos: [TouchDeviceInfo]) {
        devices = infos
        onDevicesChanged?(infos)
    }

    /// Debounced restart: plugging in a trackpad fires several notifications.
    private func scheduleRestart(after delay: TimeInterval = 0.5) {
        restartWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let bridge = self.bridge, self.isStarted else { return }
            Log.touch.info("Restarting touch devices")
            self.stopDevices(bridge)
            self.startDevices(bridge)
        }
        restartWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: Hotplug (IOKit notifications for AppleMultitouchDevice)

    private func watchForHotplug() {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notifyPort = port
        IONotificationPortSetDispatchQueue(port, .main)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceMatchingCallback = { refcon, iterator in
            TouchInput.drain(iterator)
            guard let refcon else { return }
            let me = Unmanaged<TouchInput>.fromOpaque(refcon).takeUnretainedValue()
            Log.touch.info("Multitouch device added or removed")
            me.scheduleRestart()
        }
        IOServiceAddMatchingNotification(port, kIOFirstMatchNotification,
                                         IOServiceMatching("AppleMultitouchDevice"),
                                         callback, refcon, &addedIterator)
        IOServiceAddMatchingNotification(port, kIOTerminatedNotification,
                                         IOServiceMatching("AppleMultitouchDevice"),
                                         callback, refcon, &removedIterator)
        // The iterators must be drained once to arm the notifications.
        Self.drain(addedIterator)
        Self.drain(removedIterator)
    }

    private func stopWatchingHotplug() {
        if addedIterator != 0 { IOObjectRelease(addedIterator); addedIterator = 0 }
        if removedIterator != 0 { IOObjectRelease(removedIterator); removedIterator = 0 }
        if let notifyPort { IONotificationPortDestroy(notifyPort) }
        notifyPort = nil
    }

    private static func drain(_ iterator: io_iterator_t) {
        while case let obj = IOIteratorNext(iterator), obj != 0 { IOObjectRelease(obj) }
    }
}

// MARK: - Per-device callback context

/// Lives on the multitouch thread. Reuses one buffer, so a steady stream of
/// frames doesn't allocate unless a consumer keeps a copy of the frame.
final class DeviceContext: @unchecked Sendable {
    let deviceID: UInt64
    let handler: @Sendable (TouchFrame) -> Void
    private var buffer: [Touch] = []

    init(deviceID: UInt64, handler: @escaping @Sendable (TouchFrame) -> Void) {
        self.deviceID = deviceID
        self.handler = handler
        buffer.reserveCapacity(16)
    }

    @inline(__always)
    func handle(_ raw: UnsafePointer<MTTouchRaw>?, count: Int, timestamp: Double, frame: Int32) {
        buffer.removeAll(keepingCapacity: true)
        if let raw, count > 0 {
            for i in 0..<min(count, 20) {
                let t = raw[i]
                buffer.append(Touch(
                    id: t.pathIndex,
                    state: TouchState(rawValue: t.state) ?? .notTracking,
                    x: t.normalized.position.x, y: t.normalized.position.y,
                    velocityX: t.normalized.velocity.x, velocityY: t.normalized.velocity.y,
                    size: t.zTotal, majorAxis: t.majorAxis, minorAxis: t.minorAxis, angle: t.angle))
            }
        }
        handler(TouchFrame(deviceID: deviceID, timestamp: timestamp, frameNumber: frame, touches: buffer))
    }
}

/// The C callback MultitouchSupport calls. It can't capture anything, so the
/// device context travels through `refcon`.
private let contactFrameCallback: MTContactFrameCallback = { _, touches, count, timestamp, frame, refcon in
    guard let refcon else { return 0 }
    let context = Unmanaged<DeviceContext>.fromOpaque(refcon).takeUnretainedValue()
    context.handle(touches.map { UnsafePointer($0.assumingMemoryBound(to: MTTouchRaw.self)) },
                   count: Int(count), timestamp: timestamp, frame: frame)
    return 0
}
