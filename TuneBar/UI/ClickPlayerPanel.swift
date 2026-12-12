import AppKit
import OSLog
import QuartzCore
import SwiftUI

enum PlayerPlacement {
    static let clickSize = CGSize(width: 428, height: 218)
    static let standbySize = CGSize(width: 326, height: 88)
    static let recoverySize = CGSize(width: 326, height: 124)

    static func clickSize(for state: ProviderState) -> CGSize {
        switch state {
        case .ready: clickSize
        case .closed, .connecting, .noTrack: standbySize
        case .consentRequired, .permissionRequired, .unavailable: recoverySize
        }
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

extension NSPanel {
    @MainActor
    func configurePlayerOverlay() {
        level = .popUpMenu
        animationBehavior = .none
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary, .canJoinAllApplications]
    }
}

@MainActor
final class ClickPlayerPanel: NSObject, NSWindowDelegate {
    private final class Window: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    private var window: Window?
    private var closeTask: Task<Void, Never>?
    private let presentation = ClickPresentation()
    private var playerSize = PlayerPlacement.clickSize
    private var outputPickerVisible = false
    private var attachment: (leadingX: CGFloat, menuBarBottom: CGFloat, screen: NSScreen, usesPointerFallback: Bool)?
    private weak var anchor: NSStatusBarButton?
    private weak var icon: NSView?
    private var mouseMonitor: Any?
    private var localMonitor: Any?
    private let logger = Logger(subsystem: "local.tunebar.app", category: "ClickPlayer")
    var onVisibilityChange: (Bool) -> Void = { _ in }
    var isVisible: Bool { presentation.isOpen }

    func prepare<Content: View>(@ViewBuilder content: () -> Content) {
        guard window == nil else { return }
        let size = PlayerPlacement.clickSize
        let window = Window(contentRect: CGRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        let host = NSHostingView(rootView: PlayerPresentation(content: content(), presentation: presentation))
        host.sizingOptions = []
        window.contentView = host
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.configurePlayerOverlay()
        window.isReleasedWhenClosed = false
        self.window = window
    }

    func show<Content: View>(
        under button: NSStatusBarButton, aligningTo icon: NSView? = nil,
        activationPoint: CGPoint? = nil, size: CGSize = PlayerPlacement.clickSize,
        content: @autoclosure () -> Content
    ) {
        guard !isVisible, let buttonWindow = button.window else { return }
        button.layoutSubtreeIfNeeded()
        let anchorFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let iconFrame = statusIconFrame(icon, in: button, anchorFrame: anchorFrame, window: buttonWindow)
        let clickedScreen = activationPoint.flatMap { point in NSScreen.screens.first { $0.frame.contains(point) } }
        guard let screen = clickedScreen ?? buttonWindow.screen else { return }
        let anchorX = PlayerPlacement.iconLeadingX(
            for: iconFrame, in: anchorFrame, activationPoint: activationPoint
        )
        let menuBarBottom = screen.frame.maxY - max(screen.safeAreaInsets.top, NSStatusBar.system.thickness)
        let frame = PlayerPlacement.click(
            leadingX: anchorX, size: size, visibleFrame: screen.visibleFrame, menuBarBottom: menuBarBottom
        )
        prepare(content: content)
        guard let window else { return }
        closeTask?.cancel()
        closeTask = nil
        window.delegate = self
        window.ignoresMouseEvents = false
        anchor = button
        self.icon = icon
        attachment = (anchorX, menuBarBottom, screen, anchorX != iconFrame.minX)
        playerSize = size
        outputPickerVisible = false
        window.setFrame(frame, display: false)
        window.makeKeyAndOrderFront(nil)
        presentation.isOpen = true
        onVisibilityChange(true)
        installMonitors()
        let gap = min(menuBarBottom, screen.visibleFrame.maxY) - window.frame.maxY
        let offset = window.frame.minX - anchorX
        logger.notice("Click player opened. Gap: \(gap, privacy: .public) pt. Left-edge offset: \(offset, privacy: .public) pt.")
    }

    func dismiss() {
        guard isVisible, let window else { return }
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        mouseMonitor = nil
        localMonitor = nil
        anchor = nil
        icon = nil
        attachment = nil
        window.delegate = nil
        window.ignoresMouseEvents = true
        presentation.isOpen = false
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            window.orderOut(nil)
        } else {
            closeTask = Task { [weak self, weak window] in
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard let self, !self.isVisible else { return }
                window?.orderOut(nil)
                self.closeTask = nil
            }
        }
        onVisibilityChange(false)
        logger.notice("Click player dismissed.")
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let window, notification.object as? NSWindow === window else { return }
        dismissForExternalClick(at: NSEvent.mouseLocation)
    }

    func setPlayerSize(_ size: CGSize) {
        guard size != playerSize else { return }
        playerSize = size
        resizeForContent()
    }

    func setOutputPickerVisible(_ visible: Bool) {
        guard outputPickerVisible != visible else { return }
        outputPickerVisible = visible
        resizeForContent()
    }

    private func resizeForContent() {
        guard isVisible, let window, let attachment else { return }
        let extra = outputPickerVisible && playerSize == PlayerPlacement.clickSize
            ? OutputPickerView.height + OutputPickerView.spacing : 0
        let size = CGSize(width: playerSize.width, height: playerSize.height + extra)
        let leadingX: CGFloat
        if !attachment.usesPointerFallback, let anchor, let buttonWindow = anchor.window,
           buttonWindow.screen?.frame == attachment.screen.frame {
            anchor.layoutSubtreeIfNeeded()
            let anchorFrame = buttonWindow.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            leadingX = statusIconFrame(icon, in: anchor, anchorFrame: anchorFrame, window: buttonWindow).minX
        } else {
            leadingX = attachment.leadingX
        }
        let frame = PlayerPlacement.click(leadingX: leadingX, size: size,
                                          visibleFrame: attachment.screen.visibleFrame, menuBarBottom: attachment.menuBarBottom)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            window.setFrame(frame, display: true)
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.11
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                window.animator().setFrame(frame, display: true)
            }
        }
    }

    private func statusIconFrame(_ icon: NSView?, in button: NSStatusBarButton, anchorFrame: CGRect,
                                 window: NSWindow) -> CGRect {
        if let icon, !icon.isHidden { return window.convertToScreen(icon.convert(icon.bounds, to: nil)) }
        let width = button.image?.size.width ?? 0
        return CGRect(x: anchorFrame.midX - width / 2, y: anchorFrame.minY, width: width, height: anchorFrame.height)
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

@MainActor @Observable
private final class ClickPresentation {
    var isOpen = false
}

private struct PlayerPresentation<Content: View>: View {
    let content: Content
    let presentation: ClickPresentation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content
            .environment(\.playerAnimationsActive, presentation.isOpen)
            .scaleEffect(presentation.isOpen || reduceMotion ? 1 : 0.985, anchor: .topLeading)
            .opacity(presentation.isOpen || reduceMotion ? 1 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: presentation.isOpen ? 0.11 : 0.09),
                       value: presentation.isOpen)
    }
}
