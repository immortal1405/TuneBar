import AppKit
import OSLog
import QuartzCore
import SwiftUI

enum PlayerPlacement {
    static let clickSize = CGSize(width: 428, height: 218)

    static func resizing(_ panel: CGRect, toHeight height: CGFloat) -> CGRect {
        CGRect(x: panel.minX, y: panel.maxY - height, width: panel.width, height: height)
    }

    static func iconLeadingX(for iconFrame: CGRect, in buttonFrame: CGRect, activationPoint: CGPoint?) -> CGFloat {
        if let activationPoint, !buttonFrame.insetBy(dx: -4, dy: -4).contains(activationPoint) {
            return activationPoint.x + iconFrame.minX - buttonFrame.midX
        }
        return iconFrame.minX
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
    private let logger = Logger(subsystem: "local.tunebar.app", category: "ClickPlayer")
    var onVisibilityChange: (Bool) -> Void = { _ in }
    var isVisible: Bool { window?.isVisible == true }

    func show<Content: View>(
        under button: NSStatusBarButton, aligningTo icon: NSView? = nil,
        activationPoint: CGPoint? = nil, content: Content
    ) {
        guard let buttonWindow = button.window else { return }
        button.layoutSubtreeIfNeeded()
        let anchorFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let iconFrame = icon.map { buttonWindow.convertToScreen($0.convert($0.bounds, to: nil)) }
            ?? CGRect(x: anchorFrame.midX - (button.image?.size.width ?? 0) / 2,
                      y: anchorFrame.minY, width: button.image?.size.width ?? 0, height: anchorFrame.height)
        let clickedScreen = activationPoint.flatMap { point in NSScreen.screens.first { $0.frame.contains(point) } }
        guard let screen = clickedScreen ?? buttonWindow.screen else { return }
        let anchorX = PlayerPlacement.iconLeadingX(
            for: iconFrame, in: anchorFrame, activationPoint: activationPoint
        )
        let size = PlayerPlacement.clickSize
        let menuBarBottom = screen.frame.maxY - max(screen.safeAreaInsets.top, NSStatusBar.system.thickness)
        let frame = PlayerPlacement.click(
            leadingX: anchorX, size: size, visibleFrame: screen.visibleFrame, menuBarBottom: menuBarBottom
        )
        let window = Window(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        let host = NSHostingView(rootView: PlayerPresentation(content: content))
        host.sizingOptions = []
        window.contentView = host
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
        installMonitors()
        let gap = min(menuBarBottom, screen.visibleFrame.maxY) - window.frame.maxY
        let offset = window.frame.minX - anchorX
        logger.notice("Click player opened. Gap: \(gap, privacy: .public) pt. Left-edge offset: \(offset, privacy: .public) pt.")
    }

    func dismiss() {
        guard let window else { return }
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        mouseMonitor = nil
        localMonitor = nil
        self.window = nil
        anchor = nil
        window.delegate = nil
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            window.close()
        } else {
            window.ignoresMouseEvents = true
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.20
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                window.animator().alphaValue = 0
            } completionHandler: {
                Task { @MainActor in window.close() }
            }
        }
        onVisibilityChange(false)
        logger.notice("Click player dismissed.")
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let window, notification.object as? NSWindow === window else { return }
        dismissForExternalClick(at: NSEvent.mouseLocation)
    }

    func setOutputPickerVisible(_ visible: Bool) {
        guard let window else { return }
        let extra = visible ? OutputPickerView.height + OutputPickerView.spacing : 0
        let frame = PlayerPlacement.resizing(window.frame, toHeight: PlayerPlacement.clickSize.height + extra)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            window.setFrame(frame, display: true)
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.24
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                window.animator().setFrame(frame, display: true)
            }
        }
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

    func dismissForExternalClick(at point: CGPoint) {
        if let anchor, let buttonWindow = anchor.window {
            let buttonFrame = buttonWindow.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            if buttonFrame.contains(point) { return }
        }
        dismiss()
    }
}

private struct PlayerPresentation<Content: View>: View {
    let content: Content
    @State private var visible = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content
            .scaleEffect(visible || reduceMotion ? 1 : 0.96, anchor: .topLeading)
            .opacity(visible || reduceMotion ? 1 : 0)
            .onAppear {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.21)) {
                    visible = true
                }
            }
    }
}
