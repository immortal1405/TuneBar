import AppKit
import OSLog
import SwiftUI

enum PlayerPlacement {
    static let clickSize = CGSize(width: 356, height: 136)

    static func outputMenuOrigin(in panel: CGRect, activationPoint: CGPoint) -> CGPoint {
        let x = panel.contains(activationPoint) ? activationPoint.x : panel.minX + 12
        return CGPoint(x: x, y: panel.minY - 8)
    }

    static func iconLeadingX(for buttonFrame: CGRect, imageWidth: CGFloat, activationPoint: CGPoint?) -> CGFloat {
        let center: CGFloat
        if let activationPoint, !buttonFrame.insetBy(dx: -4, dy: -4).contains(activationPoint) {
            center = activationPoint.x
        } else {
            center = buttonFrame.midX
        }
        return center - imageWidth / 2
    }

    static func click(leadingX: CGFloat, size: CGSize, visibleFrame: CGRect, menuBarBottom: CGFloat) -> CGRect {
        frame(leadingX: leadingX, top: min(visibleFrame.maxY, menuBarBottom), size: size, visibleFrame: visibleFrame)
    }

    static func frame(leadingX: CGFloat, top: CGFloat, size: CGSize, visibleFrame: CGRect) -> CGRect {
        let margin: CGFloat = 6
        let left = visibleFrame.minX + margin
        let right = visibleFrame.maxX - margin - size.width
        let x = max(left, min(leadingX, right))
        return CGRect(x: x, y: top - size.height, width: size.width, height: size.height)
    }
}

@MainActor
final class ClickPlayerPanel: NSObject, NSWindowDelegate {
    private final class Window: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    private var window: Window?
    private weak var anchor: NSStatusBarButton?
    private var mouseMonitor: Any?
    private var localMonitor: Any?
    private var activeMenu: NSMenu?
    private let logger = Logger(subsystem: "local.tunebar.app", category: "ClickPlayer")
    var onVisibilityChange: (Bool) -> Void = { _ in }
    var isVisible: Bool { window?.isVisible == true }

    func show<Content: View>(under button: NSStatusBarButton, activationPoint: CGPoint? = nil, content: Content) {
        guard let buttonWindow = button.window else { return }
        let anchorFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let clickedScreen = activationPoint.flatMap { point in NSScreen.screens.first { $0.frame.contains(point) } }
        guard let screen = clickedScreen ?? buttonWindow.screen else { return }
        let anchorX = PlayerPlacement.iconLeadingX(
            for: anchorFrame, imageWidth: button.image?.size.width ?? anchorFrame.width, activationPoint: activationPoint
        )
        let size = PlayerPlacement.clickSize
        let menuBarBottom = screen.frame.maxY - max(screen.safeAreaInsets.top, NSStatusBar.system.thickness)
        let frame = PlayerPlacement.click(
            leadingX: anchorX, size: size, visibleFrame: screen.visibleFrame, menuBarBottom: menuBarBottom
        )
        let window = Window(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: content
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: 15)))
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = .popUpMenu
        window.animationBehavior = .none
        window.collectionBehavior = [.moveToActiveSpace, .transient, .canJoinAllApplications]
        window.isReleasedWhenClosed = false
        window.delegate = self
        self.window = window
        anchor = button
        onVisibilityChange(true)
        window.setFrame(frame, display: true)
        window.makeKeyAndOrderFront(nil)
        button.highlight(true)
        // The status item's mouse-up tracking can clear its highlight after sending the action.
        Task { @MainActor [weak self, weak window, weak button] in
            guard let self, let window, self.window === window else { return }
            button?.highlight(true)
        }
        installMonitors()
        let gap = min(menuBarBottom, screen.visibleFrame.maxY) - window.frame.maxY
        let offset = window.frame.minX - anchorX
        logger.notice("Click player opened. Gap: \(gap, privacy: .public) pt. Left-edge offset: \(offset, privacy: .public) pt.")
    }

    func dismiss() {
        guard let window else { return }
        activeMenu?.cancelTracking()
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        mouseMonitor = nil
        localMonitor = nil
        self.window = nil
        anchor?.highlight(false)
        anchor = nil
        window.delegate = nil
        window.close()
        onVisibilityChange(false)
        logger.notice("Click player dismissed.")
    }

    func windowDidResignKey(_ notification: Notification) {
        guard activeMenu == nil, let window, notification.object as? NSWindow === window else { return }
        dismissForExternalClick(at: NSEvent.mouseLocation)
    }

    func popUpOutputMenu(_ menu: NSMenu, at point: CGPoint) {
        guard let window, isVisible, activeMenu == nil else { return }
        let location = PlayerPlacement.outputMenuOrigin(in: window.frame, activationPoint: point)
        activeMenu = menu
        defer { activeMenu = nil }
        menu.popUp(positioning: nil, at: location, in: nil)
        if self.window === window { window.makeKey() }
    }

    private func installMonitors() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            let point = NSEvent.mouseLocation
            MainActor.assumeIsolated { self?.dismissForExternalClick(at: point) }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [clicks, .keyDown]) { [weak self] event in
            guard let self, self.activeMenu == nil else { return event }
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

    func dismissForExternalClick(at point: CGPoint) {
        guard activeMenu == nil else { return }
        if let anchor, let buttonWindow = anchor.window {
            let buttonFrame = buttonWindow.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            if buttonFrame.contains(point) { return }
        }
        dismiss()
    }
}
