import SwiftUI
import TactCore
import ServiceManagement

struct SettingsView: View {
    let model: AppModel
    @State private var window: NSWindow?

    var body: some View {
        TabView {
            GeneralSettingsTab(model: model)
                .tabItem { Label("General", systemImage: "gearshape") }
            GesturesSettingsTab(model: model)
                .tabItem { Label("Gestures", systemImage: "hand.draw") }
            EdgeZonesSettingsTab(model: model)
                .tabItem { Label("Edge Zones", systemImage: "rectangle.dashed") }
            AboutTab(model: model)
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 570, height: 525)
        .background(HostingWindowReader { window = $0 })
        .onChange(of: window, initial: true) { updateOverlay() }
        .onChange(of: model.settings.edges) { updateOverlay() }
        .onChange(of: model.settings.isEnabled) { updateOverlay() }
        .onChange(of: model.gestureConfig) { updateOverlay() }
        .onChange(of: model.touchDevices.first?.aspectRatio) { updateOverlay() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeScreenNotification)) {
            if $0.object as? NSWindow === window { updateOverlay() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) {
            if $0.object as? NSWindow === window { updateOverlay() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) {
            if $0.object as? NSWindow === window { model.zonesOverlay.update(model: model, show: false, screen: nil) }
        }
        .onDisappear { model.zonesOverlay.update(model: model, show: false, screen: nil) }
    }

    private func updateOverlay() {
        let visible = window?.isVisible == true && window?.isMiniaturized == false
        model.zonesOverlay.update(model: model, show: visible && model.settings.edges.showZones, screen: window?.screen)
    }
}

private struct GeneralSettingsTab: View {
    @Bindable var model: AppModel
    @State private var loginStatus = SMAppService.Status.notRegistered
    @State private var loginError: String?

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                Toggle("Enable edge gestures", isOn: $settings.isEnabled)
                Picker("Activation key", selection: $settings.extras.activationKey) {
                    ForEach(ActivationKey.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .help("Hold this key before touching an edge. The gesture continues if you release the key.")
                Toggle("Launch at login", isOn: Binding(
                    get: { loginStatus == .enabled || loginStatus == .requiresApproval },
                    set: setLaunchAtLogin))
                if loginStatus == .requiresApproval {
                    Button("Review Login Items in System Settings…") { SMAppService.openSystemSettingsLoginItems() }
                }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Permissions") {
                LabeledContent("Accessibility") {
                    if model.permissions.isAccessibilityGranted {
                        Label("Granted", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button("Grant Access…") { model.permissions.requestAccessibility() }
                    }
                }
                Button("Show Welcome Window…") { model.showOnboarding() }
            }
            if model.updates.isConfigured {
                Section("Updates") {
                    Picker("Update channel", selection: Bindable(model.updates).channel) {
                        ForEach(UpdateChannel.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                }
            }
            Section("Developer") {
                Button("Open Touch Debugger…") { model.showTouchDebugger() }
            }
        }
        .formStyle(.grouped)
        .onAppear { loginStatus = SMAppService.mainApp.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginStatus = SMAppService.mainApp.status
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        let service = SMAppService.mainApp
        loginError = nil
        do {
            if enabled { try service.register() }
            else { try service.unregister() }
        } catch {
            loginError = error.localizedDescription
        }
        loginStatus = service.status
    }
}

private struct GesturesSettingsTab: View {
    let model: AppModel

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section("Feel") {
                Picker("Steps", selection: $settings.stepSize) {
                    ForEach(StepSize.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Haptic ticks", isOn: $settings.hapticsEnabled)
                Picker("Haptic engine", selection: $settings.hapticEngine) {
                    ForEach(HapticEngineKind.allCases, id: \.self) { kind in
                        Text(kind.label).tag(kind)
                    }
                }
                .disabled(!settings.hapticsEnabled)
                if settings.hapticEngine == .actuator && !model.haptics.isActuatorAvailable {
                    Text("Trackpad motor isn't available on this Mac; using System.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Fine control", isOn: $settings.edges.fineControl)
                    .help("Move farther for the same level change.")
                Toggle("Hold Shift for fine control", isOn: $settings.extras.shiftFineControl)
                    .help("Hold or release Shift during a slide to temporarily slow down the adjustment.")
                Toggle("Freeze pointer during slides", isOn: $settings.edges.frozenCursor)
            }
            Section("Double-tap actions") {
                presetPicker("Volume · \(settings.edges.volumeEdge.rawValue) edge", preset: $settings.extras.volume, supportsMute: true)
                presetPicker("Display · \(settings.edges.brightnessEdge.rawValue) edge", preset: $settings.extras.brightness)
                    .disabled(!model.brightness.isAvailable)
                presetPicker("Keyboard · top edge", preset: $settings.extras.keyboard)
                    .disabled(model.keyboard == nil)
                Text("Double-tap again to restore the previous level.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Edges") {
                Toggle("Volume · \(settings.edges.volumeEdge.rawValue) edge", isOn: $settings.edges.volumeEnabled)
                Toggle("Display · \(settings.edges.brightnessEdge.rawValue) edge", isOn: $settings.edges.brightnessEnabled)
                    .disabled(!model.brightness.isAvailable)
                Toggle("Keyboard · top edge", isOn: $settings.edges.keyboardEnabled)
                    .disabled(model.keyboard == nil)
            }
            Section("App switching") {
                Toggle("Enable bottom-edge app switching", isOn: $settings.switcherEnabled)
                if settings.switcherEnabled {
                    Slider(value: $settings.switcherDelay, in: AppSettings.switcherDelayRange, step: 0.05) {
                        Text("Switch after \(settings.switcherDelay.formatted(.number.precision(.fractionLength(2)))) s")
                    } minimumValueLabel: { Text("Faster") } maximumValueLabel: { Text("Slower") }
                    Text("Slide sideways along the bottom edge to open the switcher. Keep sliding to choose an app, then pause to switch.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func presetPicker(_ title: String, preset: Binding<TapPreset>, supportsMute: Bool = false) -> some View {
        Picker(title, selection: preset.action) {
            ForEach(TapAction.allCases.filter { supportsMute || $0 != .mute }, id: \.self) {
                Text($0.label).tag($0)
            }
        }
        if preset.wrappedValue.action == .custom {
            Stepper("\(title) custom level · \(preset.wrappedValue.customPercent)%", value: preset.customPercent, in: 0...100)
        }
    }
}

private struct AboutTab: View {
    let model: AppModel
    @State private var monitorReports: [DDCMonitorController.Report] = []

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    TactMark(size: 52)
                    VStack(alignment: .leading) {
                        Text("Tact").font(.title2.weight(.semibold))
                        Text("Version \(Bundle.main.shortVersion) (\(Bundle.main.buildNumber))")
                            .foregroundStyle(.secondary)
                        if model.updates.isConfigured {
                            Button("Check for Updates…") { model.updates.check() }
                                .disabled(!model.updates.canCheck)
                        } else {
                            Text("Updates are unavailable in this build.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section("System capabilities") {
                ForEach(model.capabilities) { cap in
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: cap.isAvailable ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(cap.isAvailable ? .green : .red)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(cap.feature)
                            Text("\(cap.api): \(cap.detail)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if !monitorReports.isEmpty {
                Section("External displays") {
                    ForEach(monitorReports) { monitor in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(monitor.name).font(.headline)
                            LabeledContent("DDC/CI brightness", value: monitor.brightness)
                            LabeledContent("DDC/CI volume", value: monitor.volume)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { monitorReports = model.monitors.reports() }
        .onReceive(NotificationCenter.default.publisher(for: DDCMonitorController.statusDidChange, object: model.monitors)
            .receive(on: DispatchQueue.main)) { _ in
                monitorReports = model.monitors.reports()
            }
    }
}

private struct EdgeZonesSettingsTab: View {
    let model: AppModel

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                EdgeZoneDiagram(config: model.gestureConfig, volumeEdge: settings.edges.volumeEdge, onToggle: toggle)
                    .aspectRatio(model.touchDevices.first?.aspectRatio ?? 1.6, contentMode: .fit)
                    .frame(height: 150)
                    .frame(maxWidth: .infinity)
            }
            Section {
                Slider(value: $settings.edges.width, in: EdgePreferences.widths, step: 0.005) {
                    Text("Edge width")
                } minimumValueLabel: { Text("Narrow") } maximumValueLabel: { Text("Wide") }
                Slider(value: $settings.edges.sensitivity, in: 0...1, step: 0.05) {
                    Text("Sensitivity")
                } minimumValueLabel: { Text("Low") } maximumValueLabel: { Text("High") }
                Toggle("Swap sides", isOn: $settings.edges.swapSides)
                Toggle("Bottom quarter only", isOn: $settings.edges.bottomQuarterOnly)
                Toggle("Show edge zones on screen", isOn: $settings.edges.showZones)
            }
        }
        .formStyle(.grouped)
    }

    private func toggle(_ edge: TrackpadEdge) {
        if edge == model.settings.edges.volumeEdge {
            model.settings.edges.volumeEnabled.toggle()
        } else if edge == model.settings.edges.brightnessEdge && model.brightness.isAvailable {
            model.settings.edges.brightnessEnabled.toggle()
        } else if edge == .top && model.keyboard != nil {
            model.settings.edges.keyboardEnabled.toggle()
        } else if edge == .bottom {
            model.settings.switcherEnabled.toggle()
        }
    }
}

extension Bundle {
    var shortVersion: String { infoDictionary?["CFBundleShortVersionString"] as? String ?? "?" }
    var buildNumber: String { infoDictionary?["CFBundleVersion"] as? String ?? "?" }
}
