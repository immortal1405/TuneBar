import AppKit
import SwiftUI

enum PlayerPlacement {
    static let clickSize = CGSize(width: 330, height: 190)

    static func click(centerX: CGFloat, size: CGSize, visibleFrame: CGRect, menuBarBottom: CGFloat) -> CGRect {
        let margin: CGFloat = 6
        let left = visibleFrame.minX + margin
        let right = visibleFrame.maxX - margin - size.width
        let x = max(left, min(centerX - size.width / 2, right))
        let top = min(visibleFrame.maxY, menuBarBottom)
        return CGRect(x: x, y: top - margin - size.height, width: size.width, height: size.height)
    }
}

@MainActor
final class ClickPlayerPanel {
    private final class Window: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    private var window: Window?
    private weak var anchor: NSStatusBarButton?
    private var mouseMonitor: Any?
    private var localMonitor: Any?
    var onVisibilityChange: (Bool) -> Void = { _ in }
    var isVisible: Bool { window?.isVisible == true }

    func show<Content: View>(under button: NSStatusBarButton, content: Content) {
        guard let buttonWindow = button.window, let screen = buttonWindow.screen else { return }
        let anchorFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let size = PlayerPlacement.clickSize
        let menuBarBottom = screen.frame.maxY - max(screen.safeAreaInsets.top, NSStatusBar.system.thickness)
        let frame = PlayerPlacement.click(
            centerX: anchorFrame.midX, size: size, visibleFrame: screen.visibleFrame, menuBarBottom: menuBarBottom
        )
        let window = Window(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: content
            .frame(width: size.width, height: size.height)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .clipShape(RoundedRectangle(cornerRadius: 16)))
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = .popUpMenu
        window.animationBehavior = .none
        window.collectionBehavior = [.moveToActiveSpace, .transient]
        window.isReleasedWhenClosed = false
        self.window = window
        anchor = button
        onVisibilityChange(true)
        window.setFrame(frame, display: true)
        window.makeKeyAndOrderFront(nil)
        installMonitors()
    }

    func dismiss() {
        guard let window else { return }
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        mouseMonitor = nil
        localMonitor = nil
        self.window = nil
        anchor = nil
        window.close()
        onVisibilityChange(false)
    }

    private func installMonitors() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            let point = NSEvent.mouseLocation
            MainActor.assumeIsolated { self?.dismissForExternalClick(at: point) }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [clicks, .keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53, event.window === self.window {
                    self.dismiss()
                    return nil
                }
            } else if event.window !== self.window {
                let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
                self.dismissForExternalClick(at: point)
            }
            return event
        }
    }

    private func dismissForExternalClick(at point: CGPoint) {
        if let anchor, let buttonWindow = anchor.window {
            let buttonFrame = buttonWindow.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            if buttonFrame.contains(point) { return }
        }
        dismiss()
    }
}
