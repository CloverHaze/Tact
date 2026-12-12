import SwiftUI
import TactCore

struct MenuBarIcon: View {
    let model: AppModel
    var body: some View {
        Group {
            if model.settings.isEnabled {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(lineWidth: 1.2)
                    .frame(width: 15, height: 15)
                    .overlay(alignment: .trailing) {
                        Capsule().frame(width: 2, height: 8).padding(.trailing, 3)
                    }
            } else {
                Image(systemName: "pause.rectangle")
            }
        }
        .accessibilityLabel("Tact")
    }
}

/// The panel that drops down from the menu bar icon.
struct MenuBarPanel: View {
    @Bindable var model: AppModel
    @Environment(\.openSettings) private var openSettings
    @State private var window: NSWindow?
    @State private var panelVisible = false
    @State private var levels = Levels()
    @State private var writeVersion = 0

    private struct Levels: Sendable {
        var sound: VolumeController.Snapshot?
        var display: BrightnessTarget?
        var keyboard: Float?
    }

    var body: some View {
        @Bindable var settings = model.settings
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 12)

            if model.status == .needsPermission {
                permissionCallout.padding(.horizontal, 10).padding(.bottom, 10)
            }

            Divider().padding(.horizontal, 10)

            VStack(spacing: 12) {
                levelRow("Sound",
                         icon: levels.sound.map { GestureCoordinator.volumeIcon($0.kind, level: $0.volume, muted: $0.isMuted) } ?? "speaker.slash.fill",
                         level: levels.sound.flatMap { $0.canSetVolume ? $0.volume : nil },
                         unavailable: levels.sound.map { $0.unavailableReason ?? "\($0.name) has no software volume control" } ?? "No sound output",
                         set: setSound)
                levelRow("Display", icon: "sun.max.fill",
                         level: levels.display.flatMap { $0.isSupported ? $0.level : nil },
                         unavailable: levels.display?.unavailableReason ?? "Brightness unavailable",
                         set: setDisplay)
                levelRow("Keyboard", icon: "light.max", level: levels.keyboard,
                         unavailable: "Backlight unavailable", set: setKeyboard)
            }
            .padding(14)

            Divider().padding(.horizontal, 10)

            HStack(spacing: 6) {
                edgeButton("Volume", icon: "speaker.wave.2.fill", isOn: $settings.edges.volumeEnabled)
                edgeButton("Brightness", icon: "sun.max.fill", isOn: $settings.edges.brightnessEnabled)
                    .disabled(!model.brightness.isAvailable)
                edgeButton("Backlight", icon: "light.max", isOn: $settings.edges.keyboardEnabled)
                    .disabled(model.keyboard == nil)
            }
            .padding(10)

            Divider().padding(.horizontal, 10)

            VStack(spacing: 2) {
                PanelRow(title: "Show edge zones",
                         systemImage: settings.edges.showZones ? "checkmark.rectangle" : "rectangle.dashed") {
                    settings.edges.showZones.toggle()
                    if settings.edges.showZones {
                        NSApp.activate()
                        openSettings()
                    }
                }
                PanelRow(title: "Touch Debugger…", systemImage: "hand.point.up.braille") {
                    model.showTouchDebugger()
                }
                PanelRow(title: "Permissions & Welcome…", systemImage: "lock.shield") {
                    model.showOnboarding()
                }
            }
            .padding(6)

            Divider().padding(.horizontal, 10)

            VStack(spacing: 2) {
                PanelRow(title: "Settings…", systemImage: "gearshape", shortcut: "⌘,") {
                    NSApp.activate()
                    openSettings()
                }
                .keyboardShortcut(",", modifiers: .command)
                PanelRow(title: "Quit Tact", systemImage: "power", shortcut: "⌘Q") {
                    NSApp.terminate(nil)
                }
                .keyboardShortcut("q", modifiers: .command)
            }
            .padding(6)
        }
        .frame(width: 326)
        .background(HostingWindowReader {
            window = $0
            updatePanelVisibility()
        })
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) {
            if $0.object as? NSWindow === window { updatePanelVisibility() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) {
            if $0.object as? NSWindow === window { updatePanelVisibility() }
        }
        .onDisappear { panelVisible = false }
        .task(id: panelVisible) {
            guard panelVisible else { return }
            await refreshLevels()
        }
    }

    private func updatePanelVisibility() {
        panelVisible = window?.isVisible == true
    }

    private func refreshLevels() async {
        let volume = model.volume
        let brightness = model.brightness
        let keyboard = model.keyboard
        let monitors = model.monitors
        while !Task.isCancelled, window?.isVisible == true {
            let version = writeVersion
            let sample = await Task.detached(priority: .userInitiated) {
                let sound = volume.snapshot()
                let display = brightness.target()
                if let target = sound?.monitor { monitors.poll(target) }
                if let target = display.monitor { monitors.poll(target) }
                return Levels(sound: sound, display: display, keyboard: keyboard?.brightness())
            }.value
            guard !Task.isCancelled, window?.isVisible == true else { return }
            if version == writeVersion { levels = sample }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    private func setSound(_ value: Float) {
        guard var output = levels.sound, output.canSetVolume,
              model.volume.defaultOutputDevice() == output.deviceID else { return }
        writeVersion += 1
        if value > 0, output.isMuted, output.canMute {
            if output.monitor == nil { model.volume.setMuted(false, output: output) }
            output.isMuted = false
        }
        model.volume.setVolume(value, output: output)
        output.volume = value
        levels.sound = output
    }

    private func setDisplay(_ value: Float) {
        guard var target = levels.display, target.isSupported,
              BrightnessController.displayUnderCursor() == target.displayID else { return }
        writeVersion += 1
        model.brightness.setBrightness(value, target: target)
        target.level = value
        levels.display = target
    }

    private func setKeyboard(_ value: Float) {
        guard let keyboard = model.keyboard else { return }
        writeVersion += 1
        keyboard.setBrightness(value)
        levels.keyboard = value
    }

    private func levelRow(_ title: String, icon: String, level: Float?, unavailable: String,
                          set: @escaping (Float) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                if let level { Text(level.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit() }
            }
            .font(.callout.weight(.medium))
            if let level {
                Slider(value: Binding(get: { level }, set: set), in: 0...1) { Text(title) }
                    .labelsHidden()
            } else {
                Text(unavailable).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func edgeButton(_ title: String, icon: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 14, weight: .medium))
                Text(title).font(.caption)
            }
            .frame(maxWidth: .infinity, minHeight: 40)
        }
        .toggleStyle(.button)
    }

    private var header: some View {
        HStack(spacing: 10) {
            TactMark(size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text("Tact").font(.headline)
                HStack(spacing: 5) {
                    Circle().fill(statusColor).frame(width: 7, height: 7)
                    Text(statusText).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Toggle("Gestures enabled", isOn: Bindable(model.settings).isEnabled)
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
                .disabled(!model.isTouchAvailable)
        }
    }

    private var permissionCallout: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("Accessibility access needed").font(.callout.weight(.medium))
                Text("Edge gestures need it to stop the page scrolling under your finger.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Grant Access…") { model.permissions.requestAccessibility() }
                    .controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
    }

    private var statusText: String {
        switch model.status {
        case .active: "Gestures active"
        case .paused: "Paused"
        case .needsPermission: "Needs Accessibility access"
        case .unavailable: "Trackpad access unavailable"
        }
    }

    private var statusColor: Color {
        switch model.status {
        case .active: .green
        case .paused: .secondary
        case .needsPermission: .orange
        case .unavailable: .red
        }
    }
}

/// A menu-style row with hover highlight.
struct PanelRow: View {
    let title: String
    let systemImage: String
    var shortcut: String? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage).frame(width: 18).foregroundStyle(.secondary)
                Text(title)
                Spacer()
                if let shortcut { Text(shortcut).foregroundStyle(.tertiary) }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 5).fill(hovering ? Color.primary.opacity(0.08) : .clear))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
