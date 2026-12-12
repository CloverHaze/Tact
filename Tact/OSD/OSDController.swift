import AppKit
import SwiftUI
import os

/// What the pill shows.
struct OSDContent: Sendable, Equatable {
    var icon: String            // SF Symbol name
    var level: Double           // 0...1
    var dimmed = false          // e.g. muted: bar shown greyed out
    var caption: String? = nil  // replaces the bar with a message
}

@MainActor
@Observable
final class OSDState {
    var content = OSDContent(icon: "speaker.wave.2.fill", level: 0)
}

/// A borderless, non-activating floating panel at the bottom centre of the
/// screen under the cursor. It never takes focus, ignores the mouse, and fades
/// out about a second after the last update.
@MainActor
final class OSDController {
    static let panelSize = CGSize(width: 360, height: 72)
    static let visibleDuration: TimeInterval = 1.0

    private let state = OSDState()
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    private var isShowing = false

    func show(_ content: OSDContent) {
        state.content = content
        let panel = self.panel ?? makePanel()
        self.panel = panel
        position(panel)

        if !isShowing {
            isShowing = true
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                panel.animator().alphaValue = 1
            }
        } else {
            // May be mid-fade-out: animate back up (this supersedes the fade).
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.06
                panel.animator().alphaValue = 1
            }
        }

        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.visibleDuration, execute: work)
    }

    private func hide() {
        guard let panel, isShowing else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.35
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // Only finish hiding if nothing re-showed the pill during the fade.
                guard let self, panel.alphaValue < 0.01 else { return }
                panel.orderOut(nil)
                self.isShowing = false
            }
        })
    }

    private func position(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        let origin = CGPoint(x: frame.midX - Self.panelSize.width / 2, y: frame.minY + 40)
        panel.setFrameOrigin(origin)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: Self.panelSize),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .popUpMenu                 // above full-screen apps and menus
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: OSDPillView(state: state))
        host.frame = CGRect(origin: .zero, size: Self.panelSize)
        panel.contentView = host
        return panel
    }
}

/// Lets the multitouch thread update the pill without hopping to the main
/// thread on every frame: only the latest content is kept, and at most one
/// main-thread update is queued at a time.
final class OSDBridge: @unchecked Sendable {
    private struct Pending { var content: OSDContent?; var scheduled = false }
    private let pending = OSAllocatedUnfairLock(initialState: Pending())
    private let controller: OSDController

    @MainActor init(controller: OSDController) { self.controller = controller }

    func post(_ content: OSDContent) {
        let schedule = pending.withLock { p -> Bool in
            p.content = content
            if p.scheduled { return false }
            p.scheduled = true
            return true
        }
        guard schedule else { return }
        DispatchQueue.main.async { [self] in
            let c = pending.withLock { p -> OSDContent? in p.scheduled = false; return p.content }
            if let c { MainActor.assumeIsolated { controller.show(c) } }
        }
    }
}

// MARK: - View

struct OSDPillView: View {
    let state: OSDState

    var body: some View {
        let c = state.content
        HStack(spacing: 12) {
            Image(systemName: c.icon)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 26)
                .contentTransition(.symbolEffect(.replace))
            levelContent(c)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .frame(height: 46)
        .background {
            Capsule().fill(.ultraThinMaterial)
            Capsule().fill(Color.black.opacity(0.45))
            Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func levelContent(_ c: OSDContent) -> some View {
        if let caption = c.caption {
            Text(caption).font(.callout.weight(.medium)).lineLimit(1)
        } else {
            LevelBar(level: c.level, dimmed: c.dimmed)
                .frame(width: 170, height: 6)
            Text("\(Int((c.level * 100).rounded()))")
                .font(.callout.weight(.semibold).monospacedDigit())
                .foregroundStyle(c.dimmed ? .secondary : .primary)
                .frame(width: 30, alignment: .trailing)
        }
    }
}

private struct LevelBar: View {
    let level: Double
    let dimmed: Bool

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18))
                Capsule()
                    .fill(Color.white.opacity(dimmed ? 0.35 : 0.95))
                    .frame(width: max(0, min(1, level)) * geo.size.width)
            }
        }
    }
}
