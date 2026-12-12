import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
private final class AppSwitcherContent {
    var apps: [NSRunningApplication] = []
    var index = 0
    var direction = 1
    var visibleRadius = 2
}

@MainActor
final class AppSwitcherOverlay {
    private let content = AppSwitcherContent()
    private var panel: NSPanel?

    /// Returns the overlay bounds in Quartz coordinates for outside-click handling.
    func show(_ apps: [NSRunningApplication], direction: Int) -> CGRect? {
        let cursor = NSEvent.mouseLocation
        let screens = NSScreen.screens
        guard let screen = screens.first(where: { $0.frame.contains(cursor) }) ?? NSScreen.main,
              let primary = screens.first else { return nil }
        let available = screen.visibleFrame
        let radius = min(apps.count - 1, max(0, Int((available.width - 108) / 148)))
        let size = CGSize(width: CGFloat(2 * radius + 1) * 74 + 40, height: 160)
        let rect = CGRect(x: available.midX - size.width / 2, y: available.midY - size.height / 2,
                          width: size.width, height: size.height)
        let panel = self.panel ?? makePanel()
        self.panel = panel
        content.direction = direction
        content.visibleRadius = radius
        replace(apps, index: 0)
        panel.setFrame(rect, display: true)
        panel.orderFrontRegardless()
        return CGRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    func replace(_ apps: [NSRunningApplication], index: Int) {
        content.apps = apps
        content.index = index
    }

    func select(index: Int) {
        withAnimation(.easeOut(duration: 0.12)) { content.index = index }
    }

    func hide() {
        panel?.orderOut(nil)
        content.apps = []
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: AppSwitcherOverlayView(content: content))
        return panel
    }
}

private struct AppSwitcherOverlayView: View {
    let content: AppSwitcherContent

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(-content.visibleRadius...content.visibleRadius, id: \.self) { offset in
                    let index = content.index + offset * content.direction
                    Group {
                        if content.apps.indices.contains(index) {
                            let app = content.apps[index]
                            AppIconView(icon: app.icon)
                                .frame(width: offset == 0 ? 53 : 43, height: offset == 0 ? 53 : 43)
                                .opacity(offset == 0 ? 1 : 0.72)
                                .accessibilityLabel(app.localizedName ?? "Application")
                        }
                    }
                    .frame(width: 66, height: 66)
                    .background(offset == 0 ? .white.opacity(0.15) : .clear, in: .rect(cornerRadius: 14))
                    .overlay {
                        if offset == 0 {
                            RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.5))
                        }
                    }
                }
            }
            if content.apps.indices.contains(content.index) {
                Text(content.apps[content.index].localizedName ?? "Application")
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                Text("\(content.index + 1) / \(content.apps.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.66))
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background {
            RoundedRectangle(cornerRadius: 24).fill(.ultraThinMaterial)
            RoundedRectangle(cornerRadius: 24).fill(.black.opacity(0.57))
            RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.16))
        }
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("App Switcher")
    }
}

struct AppIconView: View {
    let icon: NSImage?

    var body: some View {
        if let icon {
            Image(nsImage: icon).resizable().scaledToFit()
        } else {
            Image(systemName: "macwindow").resizable().scaledToFit().padding(6)
        }
    }
}
