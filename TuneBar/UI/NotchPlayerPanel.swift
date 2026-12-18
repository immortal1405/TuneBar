import AppKit
import Observation
import SwiftUI

struct NotchPlacement: Equatable {
    static let panelSize = CGSize(width: 314, height: 128)
    static let shoulderWidth: CGFloat = 17
    static let topBleed: CGFloat = 1
    let trigger: CGRect
    let panel: CGRect
    let topInset: CGFloat

    var windowFrame: CGRect {
        CGRect(x: panel.minX, y: panel.minY, width: panel.width, height: panel.height + Self.topBleed)
    }

    init?(screen: CGRect, visible: CGRect, topInset: CGFloat, left: CGRect?, right: CGRect?) {
        guard topInset > 0, let left, let right, !left.isEmpty, !right.isEmpty,
              right.minX > left.maxX else { return nil }
        let safeTop = screen.maxY - topInset
        let center = (left.maxX + right.minX) / 2
        self.topInset = topInset
        let notchWidth = right.minX - left.maxX
        let windowWidth = Self.panelSize.width + 2 * Self.shoulderWidth
        trigger = CGRect(x: left.maxX, y: safeTop, width: notchWidth, height: topInset)
        panel = PlayerPlacement.frame(
            leadingX: center - windowWidth / 2, top: screen.maxY,
            size: CGSize(width: windowWidth, height: Self.panelSize.height + topInset),
            visibleFrame: visible
        )
    }
}

@MainActor
final class NotchPlayerPanel {
    private final class Window: NSPanel {
        override var canBecomeKey: Bool { true }
        var onEscape: (() -> Void)?

        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53 {
                onEscape?()
            } else {
                super.keyDown(with: event)
            }
        }
    }

    private static let dwell: Duration = .milliseconds(18)
    private static let exitGrace: Duration = .milliseconds(80)
    private var timer: Timer?
    private var mouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var dwellTask: Task<Void, Never>?
    private var lastPointer: CGPoint?
    private var window: Window?
    private var windowPlacement: NotchPlacement?
    private var reveal: NotchReveal?
    private var closingTask: Task<Void, Never>?
    private var pending: (placement: NotchPlacement, enteredAt: ContinuousClock.Instant)?
    private var shownAt: NotchPlacement?
    private var leftAt: ContinuousClock.Instant?
    private var blockedUntilExit = false
    private var clickPlayerOpen = false
    private var trackReady = false
    private var sessionAvailable = true
    private var displaysAwake = true
    var isEnabled = PlayerPreference.notchHover.value() {
        didSet { updateSampling() }
    }
    var onVisibilityChange: (Bool) -> Void = { _ in }
    var content: (() -> PlayerView?)?
    var isVisible: Bool { reveal?.isOpen == true }

    func setTrackReady(_ ready: Bool) {
        trackReady = ready
        updateSampling()
    }

    func setClickPlayerOpen(_ open: Bool) {
        clickPlayerOpen = open
        updateSampling()
    }

    func setSessionAvailable(_ available: Bool) {
        sessionAvailable = available
        updateSampling()
    }

    func setDisplaysAwake(_ awake: Bool) {
        displaysAwake = awake
        updateSampling()
    }

    func resetContext() {
        blockedUntilExit = true
        lastPointer = nil
        hide()
        updateSampling()
    }

    private func updateSampling() {
        guard isEnabled, trackReady, !clickPlayerOpen, sessionAvailable, displaysAwake,
              NSScreen.screens.contains(where: { $0.safeAreaInsets.top > 0 }) else {
            stopFallbackTimer()
            if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
            if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
            mouseMonitor = nil
            localMouseMonitor = nil
            lastPointer = nil
            hide()
            return
        }
        guard mouseMonitor == nil else { return }
        let motion: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: motion) { [weak self] _ in
            MainActor.assumeIsolated { self?.samplePointer() }
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: motion) { [weak self] event in
            self?.samplePointer()
            return event
        }
        if window == nil, let placement = NSScreen.screens.lazy.compactMap({ Self.placement(on: $0) }).first {
            _ = prepare(at: placement)
        }
        samplePointer()
    }

    private func samplePointer() {
        let pointer = NSEvent.mouseLocation
        if pointer != lastPointer || pending != nil || leftAt != nil {
            lastPointer = pointer
            movePointer(to: pointer, over: Self.placement(at: pointer), at: .now)
        }
        updateFallbackTimer(for: pointer)
    }

    private func updateFallbackTimer(for pointer: CGPoint) {
        let needsTimer = shownAt != nil || pending != nil || leftAt != nil || Self.isPointerNearNotchTop(pointer)
        if needsTimer {
            guard timer == nil else { return }
            // Sample as a fallback where the system does not deliver a movement event behind the notch.
            let timer = Timer(timeInterval: 0.024, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.samplePointer() }
            }
            self.timer = timer
            timer.tolerance = 0.002
            RunLoop.main.add(timer, forMode: .common)
        } else {
            stopFallbackTimer()
        }
    }

    private func stopFallbackTimer() {
        timer?.invalidate()
        timer = nil
    }

    private static func isPointerNearNotchTop(_ pointer: CGPoint) -> Bool {
        NSScreen.screens.contains { screen in
            guard screen.safeAreaInsets.top > 0 else { return false }
            let bandHeight = max(80, screen.safeAreaInsets.top + 36)
            let band = CGRect(
                x: screen.frame.minX,
                y: screen.frame.maxY - bandHeight,
                width: screen.frame.width,
                height: bandHeight
            )
            return band.contains(pointer)
        }
    }

    func movePointer(to pointer: CGPoint, over target: @autoclosure () -> NotchPlacement?, at now: ContinuousClock.Instant) {
        if let shownAt {
            if shownAt.trigger.contains(pointer) || shownAt.panel.contains(pointer) {
                leftAt = nil
            } else if let leftAt {
                if leftAt.duration(to: now) >= Self.exitGrace { hide(animated: true) }
            } else {
                leftAt = now
            }
            return
        }

        guard let placement = target(), placement.trigger.contains(pointer) else {
            pending = nil
            dwellTask?.cancel()
            dwellTask = nil
            blockedUntilExit = false
            return
        }
        guard !blockedUntilExit else { return }
        if let pending, pending.placement == placement {
            if pending.enteredAt.duration(to: now) >= Self.dwell { show(at: placement) }
        } else {
            pending = (placement, now)
            dwellTask?.cancel()
            dwellTask = Task { [weak self] in
                do { try await ContinuousClock().sleep(until: now + Self.dwell) } catch { return }
                guard let self, self.pending?.enteredAt == now else { return }
                self.samplePointer()
            }
        }
    }

    private static func placement(at pointer: CGPoint) -> NotchPlacement? {
        // Avoid querying visibleFrame and auxiliary areas on every mouse move across the desktop.
        NSScreen.screens.first(where: {
            let frame = $0.frame
            return frame.contains(pointer) && pointer.y >= frame.maxY - $0.safeAreaInsets.top
        }).flatMap { placement(on: $0) }
    }

    private static func placement(on screen: NSScreen) -> NotchPlacement? {
        NotchPlacement(
            screen: screen.frame, visible: screen.visibleFrame, topInset: screen.safeAreaInsets.top,
            left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea
        )
    }

    private func show(at placement: NotchPlacement) {
        guard prepare(at: placement), let window, let reveal else { return }
        closingTask?.cancel()
        closingTask = nil
        dwellTask?.cancel()
        dwellTask = nil
        window.ignoresMouseEvents = false
        shownAt = placement
        pending = nil
        window.setFrame(placement.windowFrame, display: false)
        window.orderFrontRegardless()
        reveal.isOpen = true
        onVisibilityChange(true)
    }

    private func prepare(at placement: NotchPlacement) -> Bool {
        if window != nil, windowPlacement == placement { return true }
        guard let content = content?() else { return false }
        closeWindow()
        let reveal = NotchReveal()
        let window = Window(contentRect: placement.windowFrame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        let host = NSHostingView(rootView: NotchPresentation(content: content, placement: placement, reveal: reveal))
        host.sizingOptions = []
        window.contentView = host
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.configurePlayerOverlay()
        window.isReleasedWhenClosed = false
        // Ordering keeps hover passive. An explicit click can make the panel key for keyboard use.
        window.becomesKeyOnlyIfNeeded = false
        window.onEscape = { [weak self] in self?.resetContext() }
        self.window = window
        self.windowPlacement = placement
        self.reveal = reveal
        return true
    }

    private func hide(animated: Bool = false) {
        pending = nil
        dwellTask?.cancel()
        dwellTask = nil
        leftAt = nil
        let wasShown = shownAt != nil
        shownAt = nil
        guard let window else { return }
        reveal?.isOpen = false
        if wasShown { onVisibilityChange(false) }
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            window.ignoresMouseEvents = true
            closingTask = Task { [weak self, weak window] in
                do { try await Task.sleep(for: .milliseconds(110)) } catch { return }
                window?.orderOut(nil)
                self?.closingTask = nil
            }
        } else if animated {
            window.orderOut(nil)
        } else {
            closeWindow()
        }
    }

    private func closeWindow() {
        closingTask?.cancel()
        closingTask = nil
        window?.close()
        window = nil
        windowPlacement = nil
        reveal = nil
    }
}

@MainActor @Observable
private final class NotchReveal {
    var isOpen = false
}

private struct NotchPresentation: View {
    private static let surfaceBlack = Color(nsColor: NSColor(deviceRed: 0, green: 0, blue: 0, alpha: 1))
    let content: PlayerView
    let placement: NotchPlacement
    let reveal: NotchReveal
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let contentLift = min(5, placement.topInset)
        let visible = reveal.isOpen
        content
            .environment(\.playerAnimationsActive, visible)
            .offset(y: visible ? 0 : -12)
            .opacity(visible ? 1 : 0)
            .padding(.top, placement.topInset - contentLift + NotchPlacement.topBleed)
            .padding(.bottom, contentLift)
            .padding(.horizontal, NotchPlacement.shoulderWidth)
            .environment(\.colorScheme, .dark)
            .background(Self.surfaceBlack)
            .clipShape(NotchSurface(reveal: visible ? 1 : 0))
            .animation(reduceMotion ? nil : .easeOut(duration: visible ? 0.12 : 0.10), value: visible)
    }
}

struct NotchSurface: Shape {
    var reveal: CGFloat

    var animatableData: CGFloat {
        get { reveal }
        set { reveal = newValue }
    }

    func path(in bounds: CGRect) -> Path {
        let height = bounds.height * min(1, max(0, reveal))
        guard height > NotchPlacement.topBleed else { return Path() }
        let rect = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: height)
        let shoulderWidth = NotchPlacement.shoulderWidth
        let left = rect.minX + shoulderWidth
        let right = rect.maxX - shoulderWidth
        let shoulder = rect.minY + min(20, height * 0.55)
        let radius = max(0, min(33, rect.maxY - shoulder))
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: right, y: shoulder),
                          control: CGPoint(x: right, y: rect.minY + 1))
        path.addLine(to: CGPoint(x: right, y: rect.maxY - radius))
        path.addQuadCurve(to: CGPoint(x: right - radius, y: rect.maxY),
                          control: CGPoint(x: right, y: rect.maxY))
        path.addLine(to: CGPoint(x: left + radius, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: left, y: rect.maxY - radius),
                          control: CGPoint(x: left, y: rect.maxY))
        path.addLine(to: CGPoint(x: left, y: shoulder))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.minY),
                          control: CGPoint(x: left, y: rect.minY + 1))
        path.closeSubpath()
        return path
    }
}
