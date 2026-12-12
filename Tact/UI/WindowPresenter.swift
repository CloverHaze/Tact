import AppKit
import SwiftUI

/// Shows SwiftUI views in ordinary AppKit windows (onboarding, Touch Debugger).
/// A menu-bar-only app has no Dock icon, so we explicitly bring it forward.
@MainActor
final class WindowPresenter: NSObject, NSWindowDelegate {
    private var windows: [String: NSWindow] = [:]

    func show<Content: View>(id: String, title: String, size: CGSize, resizable: Bool,
                             @ViewBuilder content: () -> Content) {
        NSApp.activate()
        if let existing = windows[id] {
            existing.makeKeyAndOrderFront(nil)
            return
        }
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        if resizable { style.insert(.resizable) }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: style, backing: .buffered, defer: false)
        window.title = title
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: content())
        window.setContentSize(size)
        if resizable { window.contentMinSize = CGSize(width: size.width * 0.7, height: size.height * 0.7) }
        window.identifier = NSUserInterfaceItemIdentifier(id)
        window.delegate = self
        window.center()
        windows[id] = window
        window.makeKeyAndOrderFront(nil)
    }

    func close(id: String) { windows[id]?.close() }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let id = window.identifier?.rawValue else { return }
        // Tear down the SwiftUI view so its onDisappear runs (stops live updates).
        window.contentViewController = nil
        windows[id] = nil
    }
}
