import AppKit
import TactCore
import SwiftUI

@MainActor
final class AppSwitcher {
    private let workspace = NSWorkspace.shared
    private let input: SwitcherInput
    private let haptics: Haptics
    private let overlay = AppSwitcherOverlay()
    private var history = AppSwitchHistory<pid_t>()
    private var observers: [NSObjectProtocol] = []
    private var expectedActivation: (pid: pid_t, deadline: ContinuousClock.Instant)?
    private var commit: Task<Void, Never>?
    private var selection = AppSwitchSelection(index: 0)
    private var apps: [NSRunningApplication] = []
    private var deviceID: UInt64 = 0
    private var hasMovedSelection = false
    var delay: Double = 0.6

    init(input: SwitcherInput, haptics: Haptics) {
        self.input = input
        self.haptics = haptics
        input.receive = { [weak self] event in self?.receive(event) }
    }

    func start() {
        guard observers.isEmpty else { return }
        reconcile()
        let center = workspace.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                            object: workspace, queue: .main) { [weak self] notice in
            MainActor.assumeIsolated {
                guard let app = notice.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                self?.activated(app)
            }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                            object: workspace, queue: .main) { [weak self] notice in
            MainActor.assumeIsolated {
                guard let app = notice.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                self?.terminated(app)
            }
        })
        for event in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            observers.append(center.addObserver(forName: event, object: workspace, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancel() }
            })
        }
    }

    func stop() {
        cancel()
        for observer in observers { workspace.notificationCenter.removeObserver(observer) }
        observers.removeAll()
        expectedActivation = nil
    }

    func cancel() {
        commit?.cancel()
        commit = nil
        input.close()
        overlay.hide()
        apps.removeAll()
    }

    func open(deviceID: UInt64, direction: Int, finger: SwitcherInput.Finger?) {
        guard !input.isActive, !waitingForActivation() else { return }
        reconcile()
        let entries = history.recent.compactMap(application)
        guard entries.count > 1, let bounds = overlay.show(entries, direction: direction) else { return }
        apps = entries
        selection = AppSwitchSelection(index: 0)
        hasMovedSelection = false
        self.deviceID = deviceID
        input.open(bounds: bounds, direction: direction, finger: finger)
    }

    private func receive(_ event: SwitcherInput.Event) {
        guard input.isActive else { return }
        if case .cancel = event { cancel(); return }
        guard case .move(let steps, let sourceDevice) = event else { return }
        if let sourceDevice { deviceID = sourceDevice }
        if steps != 0 {
            hasMovedSelection = true
            if selection.move(by: steps, count: apps.count) { haptics.play(.step, deviceID: deviceID) }
            overlay.select(index: selection.index)
        }
        if hasMovedSelection { scheduleCommit() }
    }

    private func scheduleCommit() {
        commit?.cancel()
        let delay = delay
        commit = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.confirm()
        }
    }

    private func confirm() {
        guard input.canCommit else { return }
        guard apps.indices.contains(selection.index) else { cancel(); return }
        let selected = apps[selection.index]
        cancel()
        guard eligible(selected), selected.processIdentifier != workspace.frontmostApplication?.processIdentifier else { return }
        activate(selected)
    }

    private func activate(_ app: NSRunningApplication) {
        if app.isHidden { app.unhide() }
        expectedActivation = (app.processIdentifier, .now + .seconds(1))
        guard app.activate() else {
            expectedActivation = nil
            Log.app.info("Could not activate application \(app.processIdentifier)")
            return
        }
        history.activate(app.processIdentifier)
    }

    private func activated(_ app: NSRunningApplication) {
        guard eligible(app) else { return }
        if expectedActivation?.pid == app.processIdentifier {
            expectedActivation = nil
            return
        }
        expectedActivation = nil
        if input.isActive { cancel() }
        if history.recent.first != app.processIdentifier { history.activate(app.processIdentifier) }
    }

    private func terminated(_ app: NSRunningApplication) {
        history.remove(app.processIdentifier)
        if expectedActivation?.pid == app.processIdentifier { expectedActivation = nil }
        guard input.isActive, let removed = apps.firstIndex(where: { $0.processIdentifier == app.processIdentifier }) else { return }
        let selected = apps[selection.index].processIdentifier
        apps.remove(at: removed)
        guard apps.count > 1 else { cancel(); return }
        let replacement = apps.firstIndex { $0.processIdentifier == selected } ?? min(removed, apps.count - 1)
        selection = AppSwitchSelection(index: replacement)
        overlay.replace(apps, index: replacement)
        commit?.cancel()
        commit = nil
        hasMovedSelection = false
    }

    private func reconcile() {
        for id in history.recent where application(id) == nil { history.remove(id) }
        let running = workspace.runningApplications.filter(eligible).sorted {
            ($0.launchDate ?? .distantPast) > ($1.launchDate ?? .distantPast)
        }
        for app in running { history.include(app.processIdentifier) }
        if let front = workspace.frontmostApplication, eligible(front), history.recent.first != front.processIdentifier {
            history.activate(front.processIdentifier)
        }
    }

    private func waitingForActivation() -> Bool {
        guard let expectedActivation else { return false }
        if workspace.frontmostApplication?.processIdentifier == expectedActivation.pid {
            return false
        }
        if ContinuousClock.now < expectedActivation.deadline { return true }
        self.expectedActivation = nil
        return false
    }

    private func application(_ pid: pid_t) -> NSRunningApplication? {
        guard let app = NSRunningApplication(processIdentifier: pid), eligible(app) else { return nil }
        return app
    }

    private func eligible(_ app: NSRunningApplication) -> Bool {
        app.activationPolicy == .regular && !app.isTerminated && app.processIdentifier != ProcessInfo.processInfo.processIdentifier
    }
}
