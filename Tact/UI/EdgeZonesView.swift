import AppKit
import SwiftUI
import TactCore

/// The settings preview and overlay use the same geometry as the touch debugger.
struct EdgeZoneLayout {
    static func rectangles(in size: CGSize, config: GestureConfig) -> [(TrackpadEdge, CGRect)] {
        let sideWidth = size.width * CGFloat(config.sideZoneWidth)
        let stripHeight = size.height * CGFloat(config.topBottomZoneHeight)
        let sideTop = config.bottomQuarterOnly ? size.height * 0.75 : 0
        return [
            (.left, CGRect(x: 0, y: sideTop, width: sideWidth, height: size.height - sideTop)),
            (.right, CGRect(x: size.width - sideWidth, y: sideTop, width: sideWidth, height: size.height - sideTop)),
            (.top, CGRect(x: 0, y: 0, width: size.width, height: stripHeight)),
            (.bottom, CGRect(x: 0, y: size.height - stripHeight, width: size.width, height: stripHeight)),
        ]
    }

    static func color(_ edge: TrackpadEdge, volumeEdge: TrackpadEdge) -> Color {
        switch edge {
        case .left, .right: edge == volumeEdge ? .blue : .orange
        case .top: .purple
        case .bottom: .green
        }
    }

    static func symbol(_ edge: TrackpadEdge, volumeEdge: TrackpadEdge) -> String {
        switch edge {
        case .left, .right: edge == volumeEdge ? "speaker.wave.2.fill" : "sun.max.fill"
        case .top: "light.max"
        case .bottom: "macwindow"
        }
    }
}

struct EdgeZoneDiagram: View {
    let config: GestureConfig
    let volumeEdge: TrackpadEdge
    var onToggle: ((TrackpadEdge) -> Void)?

    var body: some View {
        GeometryReader { geometry in
            let zones = EdgeZoneLayout.rectangles(in: geometry.size, config: config)
            ZStack {
                RoundedRectangle(cornerRadius: 16)
                    .fill(.regularMaterial)
                ForEach(zones, id: \.0) { edge, rect in
                    let enabled = config.enabledEdges.contains(edge)
                    let color = EdgeZoneLayout.color(edge, volumeEdge: volumeEdge)
                    Rectangle()
                        .fill(color.opacity(enabled ? 0.32 : 0.05))
                        .overlay { Rectangle().strokeBorder(color.opacity(enabled ? 0.7 : 0.18)) }
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                }
                if let onToggle {
                    ForEach(zones, id: \.0) { edge, rect in
                        let symbol = EdgeZoneLayout.symbol(edge, volumeEdge: volumeEdge)
                        let enabled = config.enabledEdges.contains(edge)
                        Button { onToggle(edge) } label: {
                            Image(systemName: symbol)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(enabled ? EdgeZoneLayout.color(edge, volumeEdge: volumeEdge) : .secondary)
                                .frame(width: 30, height: 26)
                                .background(.regularMaterial, in: .capsule)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(label(for: edge))
                        .accessibilityValue(enabled ? "On" : "Off")
                        .position(x: min(max(rect.midX, 20), geometry.size.width - 20),
                                  y: min(max(rect.midY, 15), geometry.size.height - 15))
                    }
                }
            }
            .clipShape(.rect(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.16)) }
        }
    }

    private func label(for edge: TrackpadEdge) -> String {
        if edge == .top { return "Keyboard backlight" }
        if edge == .bottom { return "App switching" }
        return edge == volumeEdge ? "Volume" : "Display brightness"
    }
}

@MainActor
final class EdgeZonesOverlay {
    private var panel: NSPanel?

    func update(model: AppModel, show: Bool, screen: NSScreen?) {
        guard show, let screen = screen ?? NSScreen.main else {
            panel?.orderOut(nil)
            return
        }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        var config = model.gestureConfig
        if !model.settings.isEnabled { config.enabledEdges = [] }
        let width: CGFloat = 220
        let height = width / max(model.touchDevices.first?.aspectRatio ?? 1.6, 1)
        panel.contentView = NSHostingView(rootView: EdgeZoneDiagram(config: config, volumeEdge: model.settings.edges.volumeEdge))
        let area = screen.visibleFrame
        panel.setFrame(CGRect(x: area.maxX - width - 24, y: area.minY + 28, width: width, height: height), display: true)
        panel.orderFrontRegardless()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.alphaValue = 0.76
        return panel
    }
}

/// Reports the actual window so the overlay follows Settings and closes with it.
struct HostingWindowReader: NSViewRepresentable {
    let onChange: (NSWindow?) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.onChange = onChange
    }

    final class ReaderView: NSView {
        var onChange: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let window = window
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, self.window === window else { return }
                self.onChange?(window)
            }
        }
    }
}
