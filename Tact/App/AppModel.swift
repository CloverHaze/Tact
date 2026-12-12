import AppKit
import Observation
import TactCore

/// Owns the app's long-lived objects and exposes state to the SwiftUI views.
@MainActor
@Observable
final class AppModel {
    let settings = AppSettings()
    let permissions = PermissionManager()
    let updates = AppUpdates()
    let capabilities: [Capability] = CapabilityReport.probe()

    @ObservationIgnored let touchMonitor = TouchMonitor()
    @ObservationIgnored private(set) var touchInput: TouchInput!
    @ObservationIgnored let windows = WindowPresenter()
    @ObservationIgnored let monitors: DDCMonitorController
    @ObservationIgnored let volume: VolumeController
    @ObservationIgnored let brightness: BrightnessController
    @ObservationIgnored private var displayObserver: NSObjectProtocol?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored let keyboard = KeyboardBacklightController()
    @ObservationIgnored let haptics = Haptics()
    @ObservationIgnored let osd = OSDController()
    @ObservationIgnored let zonesOverlay = EdgeZonesOverlay()
    @ObservationIgnored let switcherInput: SwitcherInput
    @ObservationIgnored let switcher: AppSwitcher
    @ObservationIgnored let suppressor: EventSuppressor
    @ObservationIgnored private(set) var gestures: GestureCoordinator!

    private(set) var touchDevices: [TouchDeviceInfo] = []
    /// Becomes true once the first touch frame arrives (proves MultitouchSupport works).
    private(set) var hasReceivedTouches = false

    init() {
        let monitors = DDCMonitorController()
        self.monitors = monitors
        volume = VolumeController(monitors: monitors)
        brightness = BrightnessController(monitors: monitors)
        let switcherInput = SwitcherInput()
        self.switcherInput = switcherInput
        suppressor = EventSuppressor(switcher: switcherInput)
        switcher = AppSwitcher(input: switcherInput, haptics: haptics)
        let monitor = touchMonitor
        let coordinator = GestureCoordinator(volume: volume, brightness: brightness, keyboard: keyboard,
                                             haptics: haptics, osd: OSDBridge(controller: osd),
                                             suppressor: suppressor, monitor: monitor, switcherInput: switcherInput) { [weak self] gesture in
            DispatchQueue.main.async { self?.handleSwitcherGesture(gesture) }
        }
        gestures = coordinator
        touchInput = TouchInput { [weak self] frame in
            // Multitouch thread: keep this cheap.
            if monitor.ingest(frame) {
                DispatchQueue.main.async { self?.hasReceivedTouches = true }
            }
            coordinator.handle(frame)
        }
        touchInput.onDevicesChanged = { [weak self] devices in
            self?.touchDevices = devices
            coordinator.setDevices(devices)
            coordinator.resetAll()
        }
        settings.onChange = { [weak self] in self?.applySettings() }
        permissions.onChange = { [weak self] granted in self?.updateEventTap(granted: granted) }
    }

    var isTouchAvailable: Bool { touchInput.isAvailable }
    var touchUnavailableReason: String? { touchInput.unavailableReason }

    /// The gesture configuration for the current settings. An edge is only
    /// switched on if the API behind it works on this Mac.
    var gestureConfig: GestureConfig {
        settings.edges.gestureConfig(brightnessAvailable: brightness.isAvailable, keyboardAvailable: keyboard != nil,
                                    switcherEnabled: settings.switcherEnabled && permissions.isAccessibilityGranted,
                                    extras: settings.extras)
    }

    /// One-line status for the menu bar panel header.
    enum Status { case active, paused, needsPermission, unavailable }
    var status: Status {
        if !isTouchAvailable { return .unavailable }
        if !settings.isEnabled { return .paused }
        if !permissions.isAccessibilityGranted { return .needsPermission }
        return .active
    }

    func start() {
        updates.start()
        Log.app.info("Tact starting")
        permissions.startMonitoring()
        applySettings()
        switcher.start()
        updateEventTap(granted: permissions.isAccessibilityGranted)
        touchInput.start()
        monitors.refresh()
        displayObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                  object: nil, queue: .main) { [monitors] _ in
            monitors.refresh()
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                                         object: nil, queue: .main) { [monitors] _ in
            monitors.refresh()
        }
        if !settings.hasCompletedOnboarding || !permissions.isAccessibilityGranted {
            showOnboarding()
        }
    }

    func stop() {
        switcher.stop()
        if let displayObserver { NotificationCenter.default.removeObserver(displayObserver) }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        gestures.resetAll()          // never leave the cursor frozen
        suppressor.uninstall()
        touchInput.stop()
    }

    private func applySettings() {
        switcher.delay = settings.switcherDelay
        if !settings.isEnabled || !settings.switcherEnabled { switcher.cancel() }
        haptics.configure(enabled: settings.hapticsEnabled, engine: settings.hapticEngine)
        updateEventTap(granted: permissions.isAccessibilityGranted)
    }

    private func updateGestureOptions() {
        let edges = settings.edges
        gestures.update(.init(config: gestureConfig, isEnabled: settings.isEnabled, stepSize: settings.stepSize,
                              volumeEdge: edges.volumeEdge, frozenCursor: edges.frozenCursor,
                              fineControl: edges.fineControl, extras: settings.extras))
    }

    /// The event tap only exists while gestures are on and we're allowed to have one.
    private func updateEventTap(granted: Bool) {
        if granted && settings.isEnabled {
            suppressor.install()
        } else {
            switcher.cancel()
            gestures.resetAll()
            suppressor.uninstall()
        }
        updateGestureOptions()
    }

    private func handleSwitcherGesture(_ gesture: GestureCoordinator.SwitcherGesture) {
        guard settings.isEnabled, settings.switcherEnabled, suppressor.isInstalled else { return }
        switch gesture {
        case .open(let deviceID, let direction, let finger):
            switcher.open(deviceID: deviceID, direction: direction, finger: finger)
        }
    }

    // MARK: Windows

    func showOnboarding() {
        windows.show(id: "onboarding", title: "Welcome to Tact", size: CGSize(width: 560, height: 600),
                     resizable: false) { [unowned self] in
            OnboardingView(model: self)
        }
    }

    func closeOnboarding() {
        settings.hasCompletedOnboarding = true
        windows.close(id: "onboarding")
    }

    func showTouchDebugger() {
        windows.show(id: "debug", title: "Touch Debugger", size: CGSize(width: 900, height: 600),
                     resizable: true) { [unowned self] in
            TouchDebugView(model: self)
        }
    }
}
