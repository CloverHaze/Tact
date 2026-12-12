import SwiftUI
import TactCore

/// Live plot of every finger on the trackpad. It's for tuning gestures, so it
/// shows raw numbers. It only records frames while the window is open.
struct TouchDebugView: View {
    let model: AppModel
    @State private var selectedDevice: UInt64?
    @State private var trails = TrailStore()
    @State private var showTrails = true

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60)) { _ in
            let snap = model.touchMonitor.snapshot()
            let device = currentDevice
            let frame = device.flatMap { snap.latest[$0.id] } ?? snap.latest.values.first
            let _ = trails.update(with: frame)

            HStack(spacing: 0) {
                VStack(spacing: 10) {
                    toolbar
                    TrackpadCanvas(frame: frame, device: device, trails: showTrails ? trails : nil,
                                   config: model.gestureConfig, volumeEdge: model.settings.edges.volumeEdge,
                                   phase: snap.phase)
                        .aspectRatio(device?.aspectRatio ?? 1.6, contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(16)
                Divider()
                InfoPanel(snapshot: snap, frame: frame, devices: model.touchDevices,
                          available: model.isTouchAvailable, reason: model.touchUnavailableReason)
                    .frame(width: 280)
            }
        }
        .onAppear { model.touchMonitor.isRecording = true }
        .onDisappear { model.touchMonitor.isRecording = false }
    }

    private var currentDevice: TouchDeviceInfo? {
        model.touchDevices.first { $0.id == selectedDevice } ?? model.touchDevices.first
    }

    private var toolbar: some View {
        HStack {
            if model.touchDevices.count > 1 {
                Picker("Device", selection: Binding(get: { currentDevice?.id ?? 0 }, set: { selectedDevice = $0 })) {
                    ForEach(model.touchDevices) { Text($0.name).tag($0.id) }
                }
                .frame(maxWidth: 220)
            }
            Toggle("Trails", isOn: $showTrails).toggleStyle(.checkbox)
            Spacer()
            Text("Faded zones are disabled.")
                .foregroundStyle(.secondary)
        }
        .font(.callout)
    }
}

// MARK: - Canvas

private struct TrackpadCanvas: View {
    let frame: TouchFrame?
    let device: TouchDeviceInfo?
    let trails: TrailStore?
    let config: GestureConfig
    let volumeEdge: TrackpadEdge
    let phase: GestureEngine.Phase

    var body: some View {
        Canvas { ctx, size in
            let rect = CGRect(origin: .zero, size: size)
            let pad = Path(roundedRect: rect, cornerRadius: min(size.width, size.height) * 0.05)
            ctx.fill(pad, with: .color(Color.primary.opacity(0.06)))
            ctx.stroke(pad, with: .color(Color.primary.opacity(0.25)), lineWidth: 1)

            // The engine's real edge zones. Bright = enabled; the engaged one glows.
            ctx.clip(to: pad)
            for (edge, r) in EdgeZoneLayout.rectangles(in: size, config: config) {
                let c = EdgeZoneLayout.color(edge, volumeEdge: volumeEdge)
                let enabled = config.enabledEdges.contains(edge)
                let engaged = phase == .engaged(edge)
                ctx.fill(Path(r), with: .color(c.opacity(engaged ? 0.35 : enabled ? 0.14 : 0.04)))
                ctx.stroke(Path(r), with: .color(c.opacity(enabled ? 0.6 : 0.2)),
                           style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
            // Quarter grid.
            var grid = Path()
            for i in 1..<4 {
                let x = size.width * CGFloat(i) / 4, y = size.height * CGFloat(i) / 4
                grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: size.height))
                grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: size.width, y: y))
            }
            ctx.stroke(grid, with: .color(Color.primary.opacity(0.07)), lineWidth: 1)

            func point(_ x: Float, _ y: Float) -> CGPoint {
                CGPoint(x: CGFloat(x) * size.width, y: (1 - CGFloat(y)) * size.height)   // flip: MT y is bottom-up
            }

            if let trails {
                for trail in trails.trails.values where trail.count > 1 {
                    var p = Path()
                    p.move(to: point(trail[0].x, trail[0].y))
                    for pt in trail.dropFirst() { p.addLine(to: point(pt.x, pt.y)) }
                    ctx.stroke(p, with: .color(Color.accentColor.opacity(0.35)), lineWidth: 2)
                }
            }

            // Fingers: an ellipse with the contact's real shape and angle.
            let mmToPx = (device?.widthMM ?? 0) > 0 ? size.width / CGFloat(device!.widthMM) : size.width / 140
            for t in frame?.touches ?? [] {
                let c = point(t.x, t.y)
                let major = max(CGFloat(t.majorAxis) * mmToPx * 0.5, 10)
                let minor = max(CGFloat(t.minorAxis) * mmToPx * 0.5, 10)
                let color = color(for: t.state)
                var ellipse = ctx
                ellipse.translateBy(x: c.x, y: c.y)
                ellipse.rotate(by: .radians(-Double(t.angle)))
                let r = CGRect(x: -major, y: -minor, width: major * 2, height: minor * 2)
                ellipse.fill(Path(ellipseIn: r), with: .color(color.opacity(t.state.isTouching ? 0.55 : 0.2)))
                ellipse.stroke(Path(ellipseIn: r), with: .color(color), lineWidth: 1.5)
                ctx.draw(Text("\(t.id)").font(.caption.bold()).foregroundStyle(.white), at: c)
            }

            if frame?.touches.isEmpty ?? true {
                ctx.draw(Text("Touch the trackpad").font(.title3).foregroundStyle(.secondary),
                         at: CGPoint(x: size.width / 2, y: size.height / 2))
            }
        }
    }

    private func color(for state: TouchState) -> Color {
        switch state {
        case .makeTouch, .touching: .accentColor
        case .breakTouch: .orange
        default: .gray
        }
    }
}

// MARK: - Info panel

private struct InfoPanel: View {
    let snapshot: TouchMonitor.Snapshot
    let frame: TouchFrame?
    let devices: [TouchDeviceInfo]
    let available: Bool
    let reason: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !available {
                    Label(reason ?? "Unavailable", systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                }
                group("Devices") {
                    if devices.isEmpty { Text("None").foregroundStyle(.secondary) }
                    ForEach(devices) { d in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(d.name).font(.callout.weight(.medium))
                            Text(String(format: "%.0f × %.0f mm · family %d", d.widthMM, d.heightMM, d.familyID))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                group("Stream") {
                    row("Frames/sec", String(format: "%.0f", snapshot.framesPerSecond))
                    row("Total frames", "\(snapshot.totalFrames)")
                    row("Fingers down", "\(frame?.contactCount ?? 0)")
                    row("Timestamp", String(format: "%.3f", frame?.timestamp ?? 0))
                }
                group("Gesture") {
                    row("Phase", phaseLabel(snapshot.phase))
                    if snapshot.events.isEmpty {
                        Text("No gestures yet").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(Array(snapshot.events.enumerated().reversed()), id: \.offset) { _, item in
                        HStack {
                            Text(eventLabel(item.event))
                            Spacer()
                            Text(String(format: "%.2f", item.time)).foregroundStyle(.tertiary)
                        }
                        .font(.caption.monospacedDigit())
                    }
                }
                group("Touches") {
                    if let touches = frame?.touches, !touches.isEmpty {
                        ForEach(touches, id: \.id) { t in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("#\(t.id) · \(t.state.label)").font(.callout.weight(.medium))
                                Text(String(format: "x %.3f  y %.3f", t.x, t.y))
                                Text(String(format: "vx %+.2f  vy %+.2f", t.velocityX, t.velocityY))
                                Text(String(format: "size %.2f  axes %.1f/%.1f", t.size, t.majorAxis, t.minorAxis))
                            }
                            .font(.caption.monospacedDigit())
                        }
                    } else {
                        Text("No fingers").foregroundStyle(.secondary)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func phaseLabel(_ p: GestureEngine.Phase) -> String {
        switch p {
        case .idle: "idle"
        case .candidate: "candidate"
        case .engaged(let e): "engaged · \(e.rawValue)"
        case .rejected: "ignored (normal use)"
        }
    }

    private func eventLabel(_ e: GestureEvent) -> String {
        switch e {
        case .armed(let edge): "armed \(edge.rawValue)"
        case .slideBegan(let edge): "slide began \(edge.rawValue)"
        case .slide(let edge, let d): String(format: "slide %@ %+.3f", edge.rawValue, d)
        case .slideEnded(let edge): "slide ended \(edge.rawValue)"
        case .tap(let edge): "tap \(edge.rawValue)"
        case .doubleTap(let edge): "DOUBLE TAP \(edge.rawValue)"
        }
    }

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack { Text(label).foregroundStyle(.secondary); Spacer(); Text(value).monospacedDigit() }
            .font(.callout)
    }
}

// MARK: - Trails

/// Short position history per finger. A plain class (not observed), updated
/// once per redraw from the latest frame.
final class TrailStore {
    struct P { var x: Float; var y: Float }
    private(set) var trails: [Int32: [P]] = [:]
    private var lastFrameNumber: Int32 = -1

    func update(with frame: TouchFrame?) {
        guard let frame else { trails.removeAll(); return }
        guard frame.frameNumber != lastFrameNumber else { return }
        lastFrameNumber = frame.frameNumber
        var alive = Set<Int32>()
        for t in frame.touches where t.state.isTouching {
            alive.insert(t.id)
            trails[t.id, default: []].append(P(x: t.x, y: t.y))
            if trails[t.id]!.count > 60 { trails[t.id]!.removeFirst() }
        }
        trails = trails.filter { alive.contains($0.key) }
    }
}
