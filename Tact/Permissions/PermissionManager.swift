import AppKit
import ApplicationServices
import Observation

/// Tracks the Accessibility permission and notices when it's granted or
/// revoked while the app is running, with no relaunch needed.
///
/// Why Accessibility: from Phase 2, Tact installs a CGEventTap that briefly
/// swallows the system's own scroll and pointer events while an edge gesture
/// is active (so the page doesn't scroll and the pointer doesn't move), and it
/// freezes the cursor. macOS only allows that for apps with Accessibility access.
@MainActor
@Observable
final class PermissionManager {
    private(set) var isAccessibilityGranted: Bool = AXIsProcessTrusted()

    /// Called when Accessibility is granted or revoked.
    @ObservationIgnored var onChange: ((Bool) -> Void)?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var axObserver: NSObjectProtocol?

    func startMonitoring() {
        refresh()
        Log.permissions.info("Accessibility at launch: \(self.isAccessibilityGranted ? "granted" : "not granted", privacy: .public)")
        // macOS posts this whenever anyone's Accessibility access changes.
        axObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"), object: nil, queue: .main
        ) { [weak self] _ in
            // The TCC database is updated slightly after the notification.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        scheduleTimer()
    }

    func refresh() {
        let granted = AXIsProcessTrusted()
        if granted != isAccessibilityGranted {
            Log.permissions.info("Accessibility is now \(granted ? "granted" : "not granted", privacy: .public)")
            isAccessibilityGranted = granted
            scheduleTimer()
            onChange?(granted)
        }
    }

    /// Adds Tact to the Accessibility list (shows the system prompt the
    /// first time) and opens the right System Settings pane.
    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        openAccessibilitySettings()
    }

    func openAccessibilitySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }

    /// Poll quickly while waiting for the user, slowly afterwards to catch revocation.
    private func scheduleTimer() {
        timer?.invalidate()
        let interval: TimeInterval = isAccessibilityGranted ? 5 : 1
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        t.tolerance = interval * 0.3
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
}
